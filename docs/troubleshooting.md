# Troubleshooting

Problems actually met while building the lab, with the fix. Component guides have their own tables:
[gitops](gitops.md), [observability](observability.md), [secrets](secrets.md), [IAM](iam.md), [CI/CD](cicd.md),
[runtime security](runtime-security.md).

## Host, WSL and Docker Desktop
| Symptom | Cause | Fix |
|---|---|---|
| `docker: command not found` or a second daemon in WSL | Docker Desktop WSL integration off, or docker.io installed in Ubuntu | Docker Desktop -> Settings -> Resources -> WSL integration -> Ubuntu-24.04; there must be no `docker` service in WSL |
| `make start` fails with bind-mount / `no such file` errors after a Windows or WSL restart | Docker Desktop recreates its WSL bind mounts | `make start` runs `scripts/k3d-refresh-binds.sh` first; run it by hand if you start the cluster another way |
| Docker Desktop will not start after being force-killed | stale AF_UNIX sockets left behind | quit Docker Desktop normally; avoid killing it from Task Manager |
| `*.localhost` names do not resolve in WSL (curl, kubectl, kubelogin) | WSL and Go programs do not map `*.localhost` to 127.0.0.1 (browsers on Windows do) | use `curl --resolve host:8443:127.0.0.1`; Keycloak is reachable as `https://localhost:8443`; no hosts-file change needed |
| Browser shows certificate warnings | the lab CA is not trusted | `make ca`, then import `~/.sentinelcloud/sentinel-root-ca.crt` into Windows "Trusted Root Certification Authorities" (current user) |
| Running a script fails with `Permission denied` (exit 126) after editing it from Windows | editors working over `\\wsl.localhost` may drop the exec bit | `chmod +x <script>`; `git diff` shows `old mode 100755 / new mode 100644` |

## Cluster and platform
| Symptom | Cause | Fix |
|---|---|---|
| Pods `Pending`, `exceeded quota` | namespace ResourceQuota (limits are summed, including sidecars during rollouts) | `kubectl describe quota -n <ns>`; raise in `10-baseline` with a reason, or lower the limit |
| A pod is refused by `violates PodSecurity` or a Kyverno policy | hardening policy working | read the message; fix the manifest. Exceptions only through `kubernetes/policies/exceptions/` (namespace kyverno, platform admins) |
| Kyverno CEL policy "no such key: template" in an exception | exception written for a controller (`object.spec.template.spec`) | write it for a Pod (`object.spec`); Kyverno autogen applies it to controllers |
| `kubectl auth can-i ... 2>/dev/null` says "no" for everything | flags before the subcommand make it error out | put flags after the verb and resource; use `--subresource=exec` for exec |
| Helm release stuck "cannot re-use a name that is still in use" after a failed install | failed release left behind | `tofu import helm_release.<name> <ns>/<name>`, then apply (no uninstall needed) |
| HR app `ImagePullBackOff` after a chart-only commit | image tag derived from the wrong commit | the Makefile tags images with the last commit touching `applications/hr-api` excluding `chart/`; release with that tag |

## Identity and secrets
| Symptom | Cause | Fix |
|---|---|---|
| HR app 500 / `/readyz` says `db-unavailable` after a restart | Vault sealed (every Vault pod restart) | `make vault-unseal` |
| A test login fails right after another one | Keycloak refuses a reused TOTP code in the same 30 s window; two bad passwords < 1 s apart lock the user for 60 s | wait for the next code window; tests cache tokens and sleep between bad attempts |
| `kubectl` with an OIDC persona asks to log in again | Keycloak access tokens last 5 minutes; when the session ends kubelogin opens the login again | normal; the break-glass certificate (`make personas`) is for when Keycloak is down; it expires after 7 days |

## GitOps, observability, runtime security
| Symptom | Cause | Fix |
|---|---|---|
| `make gitops-push` refuses | uncommitted changes in `gitops/` or the chart | commit first; Argo CD deploys commits only |
| Argo CD shows Synced but the old pod still runs | Synced = objects match Git; the rollout is still in progress | wait for the rollout (`kubectl rollout status`); check the pod name before verifying a fix |
| Brief 502s during a rollout | Traefik still routes to a terminating pod | fixed by the chart's `preStop` sleep (5 s); keep it |
| Grafana panel empty for Falco or kube-audit | Alloy or audit shipper not running, or NetworkPolicy to Loki missing | `kubectl -n monitoring get pods`, `kubectl -n runtime-security get pods`; re-apply stages 60 and 80 |
| Falco events reported three times | three k3d nodes share one kernel | the `container` macro and `this_node_or_host` overrides in `security/falco/sentinel-rules.yaml` |
| Falco alert does not fire for a first detection | `increase()` ignores a counter's first sample | the rules use `increase(X[5m]) > 0 or (X unless X offset 5m)` (tests/m9/README.md) |
| After a WSL kernel update Falco does not start | eBPF/BTF changes | `tests/ebpf-gate/gate.sh`, then `make test-m9` (PB-05) |

## Getting a clean state
- `make down` / `make start`: stop and resume, all data kept.
- `make destroy`: deletes the cluster and data (asks for the cluster name); state of stages 30-50 and the
  identity files are **moved** to dated archive folders, not deleted.
- `make lab`: rebuild everything from the repository (~8 minutes with a warm image cache; tests/m5-rebuild).
