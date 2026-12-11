# ADR 0006: Observability stack (metrics, logs, alerts)

- Status: accepted (M8, 2026-12-11)
- Evidence: [tests/m8](../../tests/m8)

## Decisions

### 1. kube-prometheus-stack, owned by OpenTofu (stage 60)
One chart gives Prometheus, Alertmanager, Grafana, kube-state-metrics and the Prometheus Operator, plus a
maintained set of Kubernetes alert rules and dashboards. The values live in `monitoring/` so they can be reviewed
without OpenTofu. OpenTofu only wires them together, the same split as stages 20 and 30 (ADR 0001).
From M7, Argo CD can take over the HR app's ServiceMonitor; the platform stack stays with OpenTofu.

### 2. No node-exporter
node-exporter needs `hostNetwork`, `hostPID` and a `hostPath` of `/`. The `monitoring` namespace enforces PSA
**baseline**, and the Kyverno policy `disallow-privileged-and-host` refuses those fields everywhere. A one-off
exemption for a monitoring agent is a classic way attackers get a privileged foothold. On k3d it would also add
little: the three "nodes" are containers in one WSL VM, so node-exporter would report the same VM three times.
Node and container usage comes from the **kubelet's cAdvisor** endpoint (`container_memory_working_set_bytes{id="/"}`
is a whole node), which Prometheus scrapes over TLS with its service account.

### 3. k3s control-plane scrapes and rules are off
etcd (k3s uses kine/SQLite here), scheduler, controller-manager and kube-proxy run inside the single k3s process
and expose no separate endpoints. Their default rules would only fire "target down" forever, which trains people
to ignore alerts. The API server and kubelet are scraped.

### 4. Loki single binary + Alloy reading logs through the Kubernetes API
- **Loki** `SingleBinary` with filesystem storage on one 4 GiB PVC, TSDB schema v13, 72 h retention enforced
  by the compactor. Multi-tenancy is off (one lab). Caches, gateway, canary and MinIO are off.
  The scalable modes need object storage and several hundred MB more RAM.
- **Alloy** (Promtail was deprecated in 2025) runs as **one Deployment** using `loki.source.kubernetes`, which
  streams container logs through the API server. The usual DaemonSet reads `/var/log/pods` through a `hostPath`,
  which this namespace refuses (section 2). Trade-off: log traffic goes through the API server. That is fine at
  3 nodes and about 40 pods, but on a large cluster you would run the DaemonSet in a dedicated, tightly scoped
  namespace instead.
- Alloy also ships **Kubernetes events** (`loki.source.kubernetes_events`): OOM kills, failed scheduling,
  admission refusals. These are often the first clue in an investigation.
- Only low-cardinality fields become labels (`namespace`, `pod`, `container`, `app`, `node`, plus `level`,
  `logger` and `outcome` for the HR API). User names and request IDs stay inside the line and are filtered with
  `| json`. A label per user would create one stream per user and slow Loki down.

### 5. Network: the monitoring namespace is closed like the others
Stage 10's default deny stays in place. Inside the namespace, components talk freely. Every crossing is explicit:
- **Prometheus** egress: kubelet `:10250` on the node network, CoreDNS `:9153`, hr-api `:8000` in production and
  development. Each target namespace also opens ingress **only for pods labelled `app.kubernetes.io/name=prometheus`
  in `monitoring`** (hr-api chart).
- **API clients** (operator, kube-state-metrics, Prometheus SD, Grafana sidecars, Alloy): API server only.
- **Grafana**: ingress only from Traefik (`https://grafana.localhost:8443`, lab CA). Prometheus, Alertmanager and
  Loki have no ingress route at all. Use `kubectl port-forward` to reach them.
- Known limit: NetworkPolicies trust pod **labels**. A pod created in `monitoring` with Prometheus' label gets
  Prometheus' network paths (`tests/m8/netpol.sh` shows exactly that). The control is RBAC: developers cannot
  create pods in `monitoring` (M4/M5 roles). Cilium identity-based policies are the stronger fix (eBPF module).

### 6. Hardened, measured, on the agent nodes
Every container runs non-root with a read-only root filesystem, drops ALL capabilities and uses
`seccompProfile: RuntimeDefault`. Every workload sets explicit CPU and memory limits and runs on the agent nodes.
Requests were adjusted to the **measured** working set (Grafana: 339 Mi observed, so request 320 Mi and limit
512 Mi), so the scheduler places pods by real usage. Two quota lessons, both recorded in the test evidence:
- A container without a CPU limit gets the LimitRange default (500m). Six of them used up `limits.cpu=4`
  before Prometheus could start.
- A one-replica Deployment under a tight quota cannot use a RollingUpdate, because old and new pods must fit
  together. Grafana uses `Recreate`.

### 7. Grafana access
Local break-glass admin only: a random password created by `scripts/grafana-admin.sh` in
`~/.sentinelcloud/grafana/admin.env` (0600) and synced into a Secret. It is never in Git or OpenTofu state.
Anonymous access and sign-up are off, the cookie is secure, and update checks and analytics are off.
**Next step:** Keycloak OIDC login with realm roles mapped to Grafana roles (analyst = Viewer, platform-admin = Admin).

### 8. Alerts
The chart's default Kubernetes rules (minus those in section 3), plus `monitoring/prometheus/rules/sentinel.yaml`:
`HRApiDown` (critical), `HRApiHighErrorRate`, `HRApiSlowRequests`, `HRApiAccessDeniedBurst` (category security),
`K3dNodeMemoryHigh` and `MonitoringQuotaNearlyFull`. Each is unit-tested with `promtool test rules` in CI.
Alertmanager routes `category=security` and `severity=critical` to their own receivers. M9 connects the
incident receiver. Until then, alerts are visible in Grafana and the Alertmanager UI.
