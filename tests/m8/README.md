# M8 evidence: observability (2026-12-11)

How it works and how to use it: [docs/observability.md](../../docs/observability.md). Decisions: [ADR 0006](../../docs/adr/0006-observability.md).

Rollout was staged so the RAM cost of each part is measured: baseline, then **stage A** (metrics: Prometheus,
Alertmanager, Grafana, kube-state-metrics, operator), then **stage B** (logs: Loki and Alloy), then a right-sizing pass.

| File | What it shows | Result |
|------|---------------|--------|
| `start-failed-attempts.txt` | two failed `make start` runs after a Windows/WSL restart, diagnosis (Docker Desktop lost its WSL bind mounts) | fixed by `scripts/k3d-refresh-binds.sh` |
| `start.txt` | cluster start with the fix, nodes Ready, Vault unsealed, HR pods recovered | ok |
| `ram.txt` | `docker stats` per k3d node, WSL `free`, pod memory, at baseline / stage A / stage B / after right-sizing | see table below |
| `apply-stage-a.txt` | `make observability-metrics`, pods, quota | Apply complete |
| `hr-api-servicemonitor.txt` | hr-api chart redeployed (dev, prod) with its ServiceMonitor and Prometheus ingress rule | ok |
| `rules.txt` | `promtool check rules` + `promtool test rules` (`rules-test.yaml`: 3 test groups) | 6 rules, SUCCESS |
| `netpol-stage-a.txt` | `netpol.sh` live test after stage A | 19 passed, 0 failed |
| `apply-stage-b.txt` | `make observability` (adds Loki and Alloy) | Apply complete |
| `netpol-stage-b.txt` | `netpol.sh` after stage B (adds Loki checks) | 23 passed, 0 failed |
| `regression-m5-iam.txt` | M5 IAM/MFA/Vault suite re-run with M8 in place | 46 passed, 0 failed |
| `apply-rightsize.txt` | Grafana memory 384 Mi -> 512 Mi limit; first attempt blocked by quota; second with `Recreate`; idempotent plan | Apply complete, plan exit 0 (no changes) |
| `rbac-monitoring.txt` | `kubectl auth can-i` per persona group in `monitoring` | developers: nothing; analysts: read pods only; platform-admins: all |
| `netpol-final.txt` | `make test-m8` after right-sizing | promtool SUCCESS, 23 passed, 0 failed |
| `secrets-scan.txt` | full-history gitleaks after the M8 commits (one public `kid` false positive allowlisted) | no leaks found |

What `netpol.sh` checks (each line is PASS/FAIL in the files):
- nothing outside the namespace reaches the backends: a `development` pod is blocked from Prometheus, Alertmanager,
  Grafana (only reachable through Traefik) and Loki (so nobody can inject fake logs);
- a random pod in `monitoring` reaches Prometheus but not hr-api, the Kubernetes API or the internet;
- a pod with Prometheus' label gets exactly Prometheus' paths: hr-api :8000 and CoreDNS :9153 open; the database,
  Vault and the internet blocked;
- positive controls: zero unhealthy scrape targets, hr-api scraped in `production` and `development`, 6 rules loaded;
- Grafana over HTTPS through Traefik with the lab CA: 200 on `/api/health`, 401 on `/api/datasources` without login,
  404 on plain HTTP;
- Loki (stage B): HR API log lines, Kubernetes events, and `outcome="denied"` audit lines in the last 30 minutes.

## Memory (docker stats, per k3d node)
| Stage | server-0 | agent-0 | agent-1 | WSL used |
|-------|----------|---------|---------|----------|
| Baseline (M1-M5) | 1.19 GiB | 1.08 GiB | 1.13 GiB | 4518 MiB |
| A: metrics | 2.23 GiB | 1.96 GiB | 1.51 GiB | 5260 MiB |
| B: + Loki, Alloy | 2.37 GiB | 2.89 GiB | 1.58 GiB | 5762 MiB |
| Final (Grafana right-sized) | 2.33 GiB | 2.99 GiB | 1.63 GiB | 5713 MiB |

Most monitoring pods landed on agent-0 (agent-only affinity, the scheduler's choice). It is at 72 % of its 4 GiB
cap: an open item (topology spread or a requests bump would balance it).

## Failures on the way (kept, not hidden)
1. **Prometheus refused by the namespace quota** (`exceeded quota ... limits.cpu`). Containers without a CPU limit got
   the LimitRange default of 500m each, and the 4-CPU quota ran out. Fix: explicit limits on every container.
2. **Alertmanager Pending**: its first PVC had been bound on the server node (local-path volumes are tied to a
   node) before the agent-only affinity was set. The 3-minute-old, empty PVC and pod were deleted; it re-provisioned
   on agent-0.
3. **First `netpol.sh` run: 6 failures that were test bugs**, not platform bugs: Prometheus is distroless (no
   `wget`/`sh` to `kubectl exec` into), and the Loki checks ran before Loki existed. The test now queries Prometheus
   from a probe pod and skips Loki checks when Loki is absent. That first output was overwritten by the re-run; this
   note is the record.
4. **Grafana right-sizing hung**: the RollingUpdate needs the old and new pod at the same time, and both together
   exceed `limits.memory` 4 Gi. Helm waited for its 900 s timeout. Fix: `deploymentStrategy: Recreate` for Grafana
   (a few seconds of Grafana downtime on upgrade, acceptable for a lab dashboard). Details in `apply-rightsize.txt`.
