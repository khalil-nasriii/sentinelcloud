# Observability: Prometheus, Grafana, Alertmanager, Loki, Alloy (M8)

Decisions and trade-offs: [ADR 0006](adr/0006-observability.md). Evidence: [tests/m8](../tests/m8).

```mermaid
flowchart LR
  subgraph monitoring [namespace monitoring: PSA baseline, default deny]
    P[Prometheus<br/>3 d / 3 GB, PVC 4 Gi]
    AM[Alertmanager]
    G[Grafana]
    L[Loki single binary<br/>72 h, PVC 4 Gi]
    A[Alloy<br/>1 Deployment]
    KSM[kube-state-metrics]
    OP[Prometheus Operator]
  end
  T[Traefik :8443] -->|grafana.localhost| G
  G --> P & L & AM
  P --> AM
  P -->|:10250 TLS| K[kubelet + cAdvisor<br/>3 nodes]
  P -->|:6443| API[API server]
  P -->|:8000 /metrics| HR[hr-api prod + dev]
  P --> KSM
  A -->|pod logs + events<br/>via API server| API
  A --> L
```

## Install and use
```bash
make observability          # stage 60: grafana admin secret, kube-prometheus-stack, Loki, Alloy (~3 min)
make observability-metrics  # metrics only, no Loki/Alloy (saves ~0.5 GB)
make test-m8                # promtool rule tests + live tests (23 checks)
make grafana-password       # prints the admin user name and the file that holds the password
```
- Grafana: <https://grafana.localhost:8443> (trust the lab CA from `make ca`, as for the HR app). Folder
  **SentinelCloud** contains *HR API* and *Security investigation*. The chart's Kubernetes dashboards are there too.
- Prometheus / Alertmanager have no ingress, on purpose:
  `kubectl -n monitoring port-forward svc/kps-kube-prometheus-stack-prometheus 9090` (or `...-alertmanager 9093`).
- Useful LogQL:
  - all refused HR API calls: `{app="hr-api", outcome="denied"} | json`
  - one user's activity: `{app="hr-api", logger="hr.audit"} | json | actor="alice.employee"`
  - cluster warnings: `{job="kubernetes-events"} |= "Warning"`

## What is collected
| Source | How | Notes |
|---|---|---|
| kubelet + cAdvisor (CPU, memory, restarts, probes) | ServiceMonitor, TLS `:10250` | replaces node-exporter (ADR 0006 §2) |
| API server | ServiceMonitor `:6443` | request rates, latency, admission webhooks (Kyverno) |
| kube-state-metrics | ServiceMonitor | pod phases, quotas, deployments |
| CoreDNS | ServiceMonitor `:9153` | |
| HR API `/metrics` | ServiceMonitor in the hr-api chart | `hr_http_requests_total{route,status}`, `hr_http_request_duration_seconds` |
| Prometheus, Alertmanager, Grafana, Loki, Alloy, operator | their own ServiceMonitors | |
| Pod logs (9 namespaces) | Alloy `loki.source.kubernetes` | JSON fields of the HR API promoted: `level`, `logger`, `outcome` |
| Kubernetes events | Alloy `loki.source.kubernetes_events` | `job="kubernetes-events"` |

Not yet: Keycloak and Vault metrics (their namespaces need an ingress rule for Prometheus, and Vault needs an
`unauthenticated_metrics_access` listener setting or a token). Planned with M9 (incident response).

## Resource use (measured, tests/m8/ram.txt)
| State | k3d nodes (docker stats) | WSL used |
|---|---|---|
| Before M8 (M1-M5 running) | 3.39 GiB | 4.5 GiB |
| + metrics stack (stage A) | 5.70 GiB | 5.3 GiB |
| + Loki and Alloy (stage B) | 6.84 GiB | 5.8 GiB |
| after Grafana right-sizing | 6.95 GiB | 5.6 GiB |

Monitoring pods at the end: Grafana ~400 Mi (227 Mi Grafana + two sidecars), Prometheus ~345 Mi, Loki ~107 Mi,
Alloy ~67 Mi, the rest under 50 Mi each. The namespace quota (requests 2.5 Gi, limits 4 Gi memory, 4 CPU) holds
the whole stack, with room for M9 additions.

## Troubleshooting
| Symptom | Cause / fix |
|---|---|
| `exceeded quota: monitoring-quota ... limits.cpu` | A container without a CPU limit picked up the LimitRange default (500m). Set limits in the values file. |
| Grafana upgrade hangs, `FailedCreate ... exceeded quota` | The RollingUpdate needs two pods at once. Grafana uses `Recreate` now. |
| Pod Pending with a volume node-affinity conflict | local-path volumes are tied to a node. A PVC created before the agent-only affinity sits on the server node. If it holds no data yet, delete the PVC and pod. |
| A target is DOWN in Prometheus | Usually a NetworkPolicy: the target namespace must allow ingress from `app.kubernetes.io/name=prometheus` in `monitoring`, and stage 60 must allow the egress port. |
| No logs in Loki | `kubectl -n monitoring logs deploy/alloy -c alloy`. Look for "opened log stream" lines and push errors. |
| After a Windows/WSL restart `make start` fails with `/proc/meminfo` or `authentication-config.yaml` errors | Docker Desktop lost its WSL bind mounts. `make start` now runs `scripts/k3d-refresh-binds.sh` first (tests/m8/start-failed-attempts.txt). |
