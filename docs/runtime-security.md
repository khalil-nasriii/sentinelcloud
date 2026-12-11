# Runtime security (M9)

What runs, where it reports, how to test it, and how to respond. Decisions: [ADR 0008](adr/0008-runtime-security.md).
Evidence: [`tests/m9/`](../tests/m9/README.md). Response: [`incident-response/`](../incident-response/README.md).

## Components
| Component | Where | What it does |
|---|---|---|
| Falco 0.45.2 (DaemonSet, 3 pods) | `runtime-security`, one per node | modern eBPF probe; upstream rules + `security/falco/sentinel-rules.yaml`; JSON events on stdout; rule counters on `:8765/metrics` |
| audit-shipper (Alloy) | `runtime-security`, server node | tails `/var/lib/rancher/k3s/server/logs/audit.log` (read-only), keeps investigation-relevant API events, writes to Loki as `job=kube-audit`; counts exec/attach/port-forward made with a client certificate (`loki_process_custom_breakglass_exec_total{user}` on `:12345/metrics`, Prometheus only) |
| PolicyException `runtime-security-agents` | `kyverno` | the single exception to `disallow-privileged-and-host`, for SAs `falco` and `audit-shipper` in `runtime-security`, with compensating checks, expires 2027-12-11 |
| Alert rules `runtime.falco` | `monitoring/prometheus/rules/falco.yaml` | 6 alerts, `category: security` -> Alertmanager route `security`; each links its playbook |
| Alert rule `runtime.api-audit` | `monitoring/prometheus/rules/api-audit.yaml` | `BreakGlassExec` (INC-2026-12-11-01 follow-up 4), route `security`, playbook PB-01 |
| Kyverno `restrict-sa-token-automount` | `kubernetes/policies/` | INC follow-up 3: pods in production, development, sec-lab must not get a Kubernetes API token (allow-list: `hr-db`) |
| Dashboard panels | *SentinelCloud / Security investigation* | Falco matches by rule, Falco events table, Falco log, Kubernetes API audit log |
| `sec-lab` / `lab-target` | Argo CD Application `sec-lab` (own AppProject) | isolated target for the attack simulation, restricted PSA, default-deny network |

Installed by OpenTofu stage `80-runtime-security` (plus namespaces in 10, the Kyverno flag in 20, scrape and Loki
NetworkPolicies and alert rules in 60, Argo CD permissions for `sec-lab` in 70): `make runtime-security`.

```mermaid
flowchart LR
  subgraph node["each k3d node (one shared WSL kernel)"]
    K[(syscalls)] -->|modern eBPF| F[Falco]
  end
  F -->|JSON stdout| A[Alloy] --> L[(Loki)]
  F -->|/metrics rule counters| P[Prometheus] -->|runtime.falco rules| AM[Alertmanager<br/>route security]
  API[kube-apiserver audit.log] --> S[audit-shipper] --> L
  S -->|break-glass counter| P
  L --> G[Grafana: Security investigation]
  P --> G
  AM --> G
```

## Tuning (all in `security/falco/sentinel-rules.yaml`, each one reviewed)
| Change | Why |
|---|---|
| `container` macro = pods known to this node | one kernel for three nodes: without it every event is reported three times, and k3d node processes look like containers |
| `this_node_or_host` appended to 25 upstream rules | same reason, for rules that do not use the `container` macro (found in the first live test) |
| `k8s_api_server` = service IP 10.43.0.1 or node network on 6443 | upstream matches a DNS name, which never resolves under default-deny egress |
| API contact allowed for platform namespaces and the CloudNativePG instance manager | they are expected to watch the API |
| stdout/stdin redirect allowed for the git mirror (`git-daemon`) | the git protocol over inetd-style sockets; 40 events per hour otherwise |
| *Clear Log Activities* allowed under `/var/lib/rancher/k3s/agent/containerd/` | containerd unpacking image layers that contain `dpkg.log` |

After tuning, Falco reported **no event** outside the simulation in 40 minutes (`tests/m9/noise-review.txt`).

## Investigating (LogQL)
| Question | Query |
|---|---|
| All Falco events for a namespace | `{namespace="runtime-security", container="falco", rule=~".+"} \|= "<namespace>"` |
| Only critical | `{namespace="runtime-security", container="falco", priority="Critical"}` |
| Who exec'd into a pod | `{job="kube-audit", subresource="exec"} \|= "<pod>"` |
| What a ServiceAccount did | `{job="kube-audit"} \|= "system:serviceaccount:<ns>:<sa>"` |
| Everything one user did | `{job="kube-audit"} \|= "\"username\":\"<user>\""` |
| Refused API calls | `{job="kube-audit"} \| json \| responseStatus_code >= 401` |

The audit shipper keeps (and drops everything else): exec/attach/port-forward; all 401/403; create/update/patch/
delete of Secrets, Roles/ClusterRoles and their bindings, NetworkPolicies and Kyverno objects; Secret reads by
non-system users. The raw log stays on the node (k3s rotation).

## Testing
```bash
make falco-rules-check   # upstream + local rules load in the pinned Falco image (offline)
make test-m9             # promtool unit tests for the alerts + live tests (36 checks, runs the attack simulation)
make attack-sim          # the simulation alone (prints start=... for the investigation)
```
The simulation (`tests/m9/attack-sim.sh`) only runs harmless commands in `sec-lab/lab-target`: `id`, a `find` for
key files, a refused `cat /etc/shadow`, one API request with the pod token, and `/bin/true` run from a memfd.

## Operating notes
- Falco needs a kernel with BTF and the modern probe: on a WSL update, run `tests/ebpf-gate/gate.sh` first.
- `FalcoDown` fires when fewer than 3 instances are scraped for 5 minutes (PB-05).
- Rule changes: edit `sentinel-rules.yaml`, `make falco-rules-check`, `make runtime-security`, `make test-m9`.
- To replay the worked incident: revert commit `41dbe60` (it restores the two mistakes in `sec-lab`), `make gitops-push`.
