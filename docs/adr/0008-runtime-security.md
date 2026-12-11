# ADR 0008: Runtime security with Falco, and the API audit log in Loki

- Status: accepted (2026-12-11)
- Evidence: `tests/m9/`. Guide: `docs/runtime-security.md`. Response: `incident-response/`.

## Context
M4 to M8 *prevent* (PSA, Kyverno, NetworkPolicies, Vault, signed images) and *observe* the application.
Nothing yet watches what processes inside containers do: a shell opened with a stolen admin credential, a
mounted token used against the API, a binary run from memory. The eBPF gate (ADR 0002) showed that Falco
0.45.2 with the modern eBPF probe and Tetragon both work on this kernel.

## Decision
1. **Falco 0.45.2** (chart 9.2.2), modern eBPF probe, **least-privileged mode**: capabilities BPF, PERFMON,
   SYS_RESOURCE and SYS_PTRACE instead of `privileged: true`; no hostPID, no hostNetwork. A Helm post-renderer
   makes every host mount read-only (the chart leaves two writable).
   Tetragon is not installed in the core cluster: its enforcement (`Sigkill`) is shown in the eBPF gate, and a
   second agent costs RAM for little extra detection here. It remains the option for in-kernel enforcement.
2. **Own namespace `runtime-security`** instead of `security`: the agents need PSA `privileged`, and Vault's
   namespace must stay at `baseline`. PSA cannot say "read-only hostPath and these four capabilities", so
   Kyverno does: **one PolicyException** (`kubernetes/policies/exceptions/runtime-security-agents.yaml`) for
   ServiceAccounts `falco` and `audit-shipper` in that namespace only, with compensating checks (never privileged,
   no host namespaces, all hostPaths read-only, capability allow-list) and an expiry date. Kyverno honours
   exceptions only in namespace `kyverno` (platform admins only).
3. **No new pipeline components.** Falco writes JSON to stdout -> Alloy -> Loki (every event); Falco's
   `/metrics` rule counters -> Prometheus -> alert rules (`monitoring/prometheus/rules/falco.yaml`) ->
   Alertmanager route `security`. falcosidekick and falco-talon are not installed (RAM, and nothing that can act
   on the cluster automatically).
4. **Rules ship with the image** (falcoctl disabled: no download from the internet at start or weekly). Local
   tuning in `security/falco/sentinel-rules.yaml`, validated offline (`make falco-rules-check`).
5. **One kernel, three nodes.** k3d nodes are containers on the same Docker Desktop kernel, so every Falco instance
   sees every syscall of the VM. The `container` macro is narrowed to pods that the local node's containerd knows
   (`k8s.ns.name != ""`). This removes the triple alerts and the k3d node processes (kubelet, containerd), which
   have no pod metadata. Rules that do not use the `container` macro (fileless execution, private-key search
   and 23 others) are scoped the same way by an appended condition (`this_node_or_host`): pod events only from
   the pod's node, VM-level events (container.id = host) everywhere. On a real cluster (one kernel per node) both
   overrides are harmless.
6. **API audit log to Loki**: a second Alloy (`audit-shipper`) on the server node tails the k3s audit log
   (hostPath, read-only) and keeps what investigations need: exec/attach/port-forward, Secret access by humans and
   all Secret writes, RBAC/NetworkPolicy/Kyverno writes, every 401/403. The raw log is ~50 MB/hour.
   Added after INC-2026-12-11-01: the same pipeline counts exec/attach/port-forward made with an X.509 client
   certificate (break-glass), scraped by Prometheus, alert `BreakGlassExec`. A counter in the shipper rather than a
   Loki ruler alert keeps every security alert on one path (Prometheus rules with promtool tests -> Alertmanager
   route `security`); the counter's `user` label has few values (people with a certificate, plus `system:admin`).
7. **A lab target managed by Argo CD** (`sec-lab`, own AppProject) for controlled tests, so the worked incident
   is remediated through Git like a real one.

## Consequences
- Detection, not prevention: Falco alerts after the fact. Prevention stays with PSA/Kyverno/NetworkPolicies;
  the incident record shows both layers.
- The upstream `Contact K8S API Server From Container` matches the API by DNS name, which Falco resolves itself;
  with default-deny egress it never would. Overridden to the k3s service IP and node port 6443.
- `Read sensitive file untrusted` needs a *successful* open: a non-root pod that is refused reading
  `/etc/shadow` raises nothing. Accepted (the refusal itself is the control); noted in the playbooks.
- Falco runs on the control-plane node too (tolerations), and the audit shipper runs as uid 0 there (the log is
  root-only). Both are inside the exception's limits and listed in the threat model.
- A WSL kernel update can change eBPF behaviour: re-run `tests/ebpf-gate/gate.sh` and `make test-m9`.
- Known limitations of this kernel/setup, from the Falco start logs: BPF iterators are off (Falco is not in the
  root PID namespace, by design: no hostPID), so processes that started before Falco are learned from their next
  syscall; the TOCTOU-mitigation tracepoints (`sys_enter_connect`, `open`...) are not available, so a rule
  matching a path or address could in theory be raced. Detection continues; recorded, not mitigated.
- Alert rules count a rule's *first* match too (Falco creates the counter at 1; `increase()` alone misses it).
- Cost (measured, `tests/m9/ram.txt`): Falco ~70 MiB per node, audit shipper ~66 MiB, lab target 8 MiB; WSL
  used memory 6498 -> 7086 MiB. The server node is at 85% of its 4 GiB.
