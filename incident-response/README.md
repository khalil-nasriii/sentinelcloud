# Incident response runbooks

Alert rules link here (`runbook` annotation). M9 extends this with Falco/Tetragon detections and full
playbooks (record, investigate, contain, remediate, lessons learned). M8 provides the first two.

## Where to look
| Question | Tool |
|---|---|
| What is firing? | Grafana: *SentinelCloud / Security investigation*, the "Firing alerts" panel. Alertmanager: `kubectl -n monitoring port-forward svc/kps-kube-prometheus-stack-alertmanager 9093` |
| Who was refused, on what? | Same dashboard: "Refused requests by actor and resource" (Loki: `{app="hr-api", outcome="denied"} \| json`) |
| What did a user do? | Loki: `{app="hr-api", logger="hr.audit"} \| json \| actor="<user>"` |
| What changed in the cluster? | Loki: `{job="kubernetes-events"}`. The Kubernetes API audit log is on the server node (M9 ships it to Loki) |
| Is a pod short of memory or CPU? | Grafana: *SentinelCloud / HR API* and the built-in *Kubernetes / Compute Resources* dashboards |

## HRApiAccessDeniedBurst (category: security)
More than 20 refused requests (401/403) in 5 minutes in one namespace.
1. **Scope it.** In the dashboard, check whether one actor or many, and one resource or many. A single
   authenticated user getting 403 on admin routes means privilege probing. Many 401s from "anonymous" mean
   token guessing or replay.
2. **Check that it is not a deploy.** Did someone just change roles in Keycloak (`infrastructure/opentofu/40-realm`)
   or roll out the app? Check the events stream and `git log`.
3. **Contain** (if malicious): disable the user in Keycloak, which ends their sessions (tokens last 5 minutes).
   Account lockout already throttles password guessing (M5).
4. **Record**: time window, actor(s), resources, decision. Save the Loki query and its result.

## HRApiDown (critical)
No healthy `hr-api` scrape target in a namespace for 2 minutes.
1. `kubectl -n <ns> get pods -l app.kubernetes.io/name=hr-api` and `describe` the failing pod.
2. Common causes in this lab: Vault sealed after a restart (`make vault-unseal`), database not ready, image not
   in the local registry, Kyverno refusing a changed manifest (see the events stream).
3. Check `/readyz` from inside the cluster. It reports `db-unavailable` when the database is the cause.
