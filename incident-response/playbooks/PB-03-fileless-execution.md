# PB-03: Fileless execution or dropped binary (critical)

| | |
|---|---|
| Alert | `FalcoCriticalEvent` (critical) with `rule_name` = Fileless execution via memfd_create, Drop and execute new binary in container, Execution from /dev/shm, Detect release_agent File Container Escapes |
| Typical causes | malware staged in memory or in a writable directory; container escape attempts |

This is the strongest signal Falco gives here: SentinelCloud images run with a read-only root filesystem, so
code that did not come with the image has to run from memory, `/tmp` or `/dev/shm`. Assume compromise until
proven otherwise.

## 1. Triage (immediately)
1. Falco event: pod, node, parent process (`proc.pname`), UID. In INC-2026-12-11-01 the parent was `python`
   started through `kubectl exec`.
2. Audit log: who started the parent (exec?), or did the application itself spawn it (no exec in the audit
   log = the application was exploited).

## 2. Contain (do not wait for the full investigation)
1. Cut the network: make sure only the default-deny applies to the pod (remove extra allow rules through Git
   or, if Git is too slow for the situation, label the pod out of its allow rules and record that drift; Argo CD
   will revert labels, so this buys minutes, not hours).
2. Preserve: `kubectl get pod -o yaml`, `kubectl logs --all-containers`, the Falco events (Loki keeps them).
3. Replace the pod (delete it; the Deployment recreates it from the known-good image). Memory-only payloads
   die with it.

## 3. Investigate
- Was the escape attempt successful? Check Falco events on the **node** (container.id = host) around the same
  time, and the other rules of PB-01/02/04 for the same pod.
- Which vulnerability allowed execution? Trivy report of the running image (`scripts/trivy-gate.sh <image>`)
  and the application logs before the event.

## 4. Remediate (through Git), verify, record
Patch the vulnerable component or remove the capability that made execution possible (e.g. a writable
`emptyDir` mounted `exec`), release through `make release`, verify as in PB-01, record.
