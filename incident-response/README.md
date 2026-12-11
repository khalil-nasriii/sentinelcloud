# Incident response runbooks

Alert rules link here (`runbook` annotation). M8 provides the two application runbooks below. M9 adds runtime
detection (Falco) and the Kubernetes API audit log in Loki, five playbooks and one worked incident.

## Runtime-security playbooks (M9)
| Alert | Playbook |
|---|---|
| FalcoShellInContainer, BreakGlassExec (audit log: exec with a client certificate) | [PB-01 Interactive shell in a container](playbooks/PB-01-shell-in-container.md) |
| FalcoSecurityEvent (credential search, sensitive reads) | [PB-02 Credential access](playbooks/PB-02-credential-access.md) |
| FalcoCriticalEvent (fileless execution, dropped binary, escape) | [PB-03 Fileless execution](playbooks/PB-03-fileless-execution.md) |
| FalcoApiContactFromWorkload | [PB-04 API contact from a workload](playbooks/PB-04-api-contact-from-workload.md) |
| FalcoDown, FalcoEventsDropped | [PB-05 Detector blind](playbooks/PB-05-detector-blind.md) |

Worked example, end to end (detection, investigation in Loki, remediation through Git and Argo CD,
verification): [INC-2026-12-11-01](incidents/INC-2026-12-11-01.md). Use it as the template for new records.

## Where to look
| Question | Tool |
|---|---|
| What is firing? | Grafana: *SentinelCloud / Security investigation*, the "Firing alerts" panel. Alertmanager: `kubectl -n monitoring port-forward svc/kps-kube-prometheus-stack-alertmanager 9093` |
| Who was refused, on what? | Same dashboard: "Refused requests by actor and resource" (Loki: `{app="hr-api", outcome="denied"} \| json`) |
| What did a user do? | Loki: `{app="hr-api", logger="hr.audit"} \| json \| actor="<user>"` |
| What changed in the cluster? | Loki: `{job="kubernetes-events"}`; who did it: `{job="kube-audit"}` (exec/attach/port-forward, 401/403, writes to Secrets, RBAC, NetworkPolicies and Kyverno objects, Secret reads by non-system users) |
| What ran inside a container? | Loki: `{namespace="runtime-security", container="falco", rule=~".+"}`; dashboard panels "Falco events" and "Kubernetes API audit" |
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
