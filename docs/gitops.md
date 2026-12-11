# GitOps: Argo CD (M7)

Decisions: [ADR 0007](adr/0007-gitops.md). Evidence: [tests/m7](../tests/m7).

```mermaid
flowchart LR
  dev[Developer commit] -->|make test push| reg[(Local registry<br/>127.0.0.1:5001)]
  reg -->|Trivy gate| rel[make release ENV TAG<br/>= commit of the tag]
  rel -->|make gitops-push<br/>kubectl exec, platform-admin| mir[git-mirror<br/>read-only git://]
  mir -->|fetch| rs[argocd-repo-server<br/>helm template]
  rs --> ctl[argocd-application-controller<br/>Roles in dev + prod only]
  ctl --> devns[development]
  ctl --> prodns[production]
  ui[https://argocd.localhost:8443] --> srv[argocd-server]
  srv --> rs
```

## Install
```bash
make gitops          # mirror image (Trivy-gated), namespace gitops, Argo CD, admin password, push, projects + root app
make gitops-status   # sync/health/revision per Application
make test-m7         # 40 live checks (tests/m7/gitops.sh)
make argocd-password # where the break-glass password is (never printed)
```
Open <https://argocd.localhost:8443> (trust the lab CA from `make ca`), user `admin`.

## Day-to-day
| I want to… | Do |
|---|---|
| ship a code change to dev | commit the code, `make push` (tests + image), `make release ENV=dev TAG=<sha>` |
| promote dev to prod | `make release ENV=prod TAG=<same sha>` |
| roll back | `git revert <release commit>` then `make gitops-push` (Argo CD syncs in seconds) |
| change chart/config | commit, `make gitops-push` |
| see what runs where | `make gitops-status` or the UI |

`make release` refuses an image that is not in the registry or fails the Trivy gate. A typo committed by hand
is still possible; the demo shows what happens then (the old pods keep serving) and how a revert fixes it.
`make deploy-dev/prod` refuse to run once Argo CD owns the app: a manual `helm upgrade` would be reverted.

## What is managed where
| Object | Owner | Why |
|---|---|---|
| Argo CD itself, mirror, RBAC, NetworkPolicies | OpenTofu stage 70 | platform, changes rarely, needs admin |
| AppProjects + root Application (`gitops/bootstrap`) | platform admin (`make gitops-bootstrap`) | a commit must not widen its own boundary |
| Applications (`gitops/apps`) | Argo CD (root app-of-apps) | adding an environment = a commit |
| HR chart + image tags (`applications/hr-api/chart`) | Argo CD | releases are commits |
| Namespace quota, LimitRange, default-deny, RBAC | OpenTofu stage 10 | blacklisted in the project |

## Moving to GitHub (done 2026-12-11: source = https://github.com/khalil-nasriii/sentinelcloud.git)
```bash
make gitops-repo URL=https://github.com/<user>/sentinelcloud.git   # rewrites every repository URL in gitops/ (8 since M9)
git commit -am "gitops: source = GitHub"
make gitops            # stage 70 opens repo-server HTTPS egress by itself when the source is GitHub
make gitops-push       # pushes main to GitHub (and to the mirror, kept as a fallback)
make gitops-bootstrap  # projects + root app
```
The repository is public, so no credential is needed. Since the switch, "who may deploy" is "who may push to
`main` on GitHub". Branch protection (on since 2026-12-11) requires a pull request with the 5 CI checks green;
only the admin can bypass it, which `make gitops-push` and `make release` do ([checklist](github-checklist.md), step 3). The mirror can be removed
later (stage 70 `mirror.tf`); `tests/m7/gitops.sh` checks whichever source is configured.

## Troubleshooting
| Symptom | Cause / fix |
|---|---|
| `make gitops-push`: "commit gitops/ and the chart first" | Argo CD deploys commits; uncommitted files would never arrive. |
| push rejected `non-fast-forward` | The mirror is append-only. Rewritten history (e.g. the noreply e-mail change) cannot go there; after the GitHub move it is no longer used. |
| App `Progressing` for minutes, pod `ImagePullBackOff` | Wrong tag in values-*.yaml. `git revert` the release commit. |
| App `Unknown`, "permission denied" in conditions | The project or the controller's Roles do not cover that namespace/kind (by design for anything outside dev/prod). |
| Argo CD pods Pending, `exceeded quota` | gitops quota is 3 CPU (limits): a rolling update of a 1-CPU pod does not fit; see ADR 0007. |
| Prometheus targets `argocd-*` DOWN | Stage 60 must be applied after stage 70 (egress 8082-8084). |
