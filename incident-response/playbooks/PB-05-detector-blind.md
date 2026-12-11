# PB-05: Runtime detection is blind (Falco down or dropping events)

| | |
|---|---|
| Alerts | `FalcoDown` (critical: fewer than 3 instances scraped for 5 minutes), `FalcoEventsDropped` (warning) |
| Typical causes | pod evicted or OOM-killed, DaemonSet deleted or changed, a Kyverno/PSA change refusing the pod, a WSL kernel update breaking the eBPF probe, an attacker stopping the detector |

A detector that stops is exactly what an attacker wants. Treat it as a security event until explained.

## 1. Triage
1. `kubectl -n runtime-security get ds,pods -o wide` and `describe` the missing pod.
2. Events stream: `{job="kubernetes-events"} |= "runtime-security"` (FailedCreate from admission, OOMKilled,
   Evicted).
3. Who changed it? Audit log: `{job="kube-audit", resource=~"daemonsets|policyexceptions|validatingpolicies"}`
   (writes are kept by the audit shipper).
4. Kernel: Falco logs `Opening 'syscall' source with modern BPF probe` on a healthy start. If it fails after a
   WSL update, re-run `tests/ebpf-gate/gate.sh` (ADR 0002).

## 2. Restore
- Configuration drift: `make runtime-security` (stage 80) puts Falco and its exception back. If the exception
  expired (`expiresAt`), review it and renew it in Git; that is the yearly review working as intended.
- Memory: Falco uses ~70 MiB per node (limit 512 MiB). On this lab the control-plane node is the fullest
  (85% after M9); check `kubectl top nodes` before raising limits.

## 3. Close the gap
The time Falco was blind is a gap in detection: list it in the record, and look in the API audit log (which
does not depend on Falco) for `exec`, Secret access and RBAC changes during that window.
