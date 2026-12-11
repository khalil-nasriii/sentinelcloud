# ADR 0007: GitOps with Argo CD

- Status: accepted (M7, 2026-12-11)
- Evidence: [tests/m7](../../tests/m7). Guide: [docs/gitops.md](../gitops.md)

## Context
Until M6, `make deploy-dev/prod` ran `helm upgrade` from the workstation: whoever had kubectl rights could deploy
anything, and the cluster's state was whatever the last command left. M7 makes Git the only way to change the HR
application, and makes the deployer itself a small target.

## Decisions

### 1. Argo CD (chart 10.20.9 = v3.6.6), installed by OpenTofu stage 70
Pull-based: the cluster fetches from Git, so CI never needs cluster credentials (with GitHub, the push-based
alternative would put a kubeconfig into GitHub secrets). Argo CD was chosen over Flux for its UI, which matters
for the demo and for a security analyst reviewing what is deployed. The CLI is pinned to the same version
(`tools.yml`). Dex, notifications, the ApplicationSet controller and the commit server are off (unused, and
each is attack surface and RAM). Measured (tests/m7/ram.txt): the gitops pods' working sets add up to about
225 MiB, but WSL memory grew by 1.1 GiB over the M7 session (API-server watches, image layers, page cache, the
release/rollback demo), so budget about 1 GiB.

### 2. Git source: an in-cluster, read-only mirror until the GitHub push
GitHub is the intended source, but the repository is not pushed yet (no GitHub login on this machine). Rather than
wait or fake it, Argo CD reads `git://git-mirror.gitops.svc.cluster.local/sentinelcloud.git`:
- **read path**: `git daemon` without receive-pack: anyone who can reach it can only clone. A NetworkPolicy lets
  only the Argo CD repo-server reach it. Read-only Git needs no credential, so none can leak.
- **write path**: `make gitops-push` runs `git push` over git's `ext::` transport through `kubectl exec`. Pushing
  therefore requires `pods/exec` in namespace `gitops`, which only `sentinel:platform-admins` have. On GitHub
  that role is played by branch protection + pull-request review.
- **append-only**: `receive.denyNonFastForwards` and `receive.denyDeletes`: deployed history cannot be rewritten.
- Own image (Alpine 3.22 + git-daemon, built locally, Trivy-gated). `alpine/git` was tried first and has no
  `git daemon`. Our own gate then blocked the first build (7 fixable HIGH in the base layer). Fixed with `apk upgrade`.
- Moving to GitHub: `make gitops-repo URL=...` rewrites every repository URL (6 places, one command), then stage 70 with
  `-var allow_github_egress=true` opens HTTPS egress for the repo-server only.
  Alternatives rejected: Gitea (≈200 MB RAM, a user database and a web UI to secure, for a temporary need);
  a hostPath to the WSL repo (needs a PSA/Kyverno exception and shares uncommitted files).

### 3. Argo CD has no cluster-wide rights
The chart's default gives the application controller a ClusterRole on `*/*`, i.e. a compromised Argo CD owns
the cluster. Here `createClusterRoles: false`, and:
- the in-cluster cluster is registered with `namespaces: development,production,gitops` and
  `clusterResources: false`, so the controller never watches or changes anything else;
- the controller has Roles in `development` and `production` (all verbs) and read-only in `gitops`;
- the API server (UI) has read-only Roles there.
Tested (tests/m7/gitops.sh): no Vault/Keycloak/kube-system access, no namespaces, no ClusterRoleBindings,
no nodes. Residual risk: inside the two app namespaces the controller can read Secrets (needed to manage them).

### 4. AppProjects are the policy boundary and are not managed from Git
- `default` project locked (no source, no destination): nothing deploys by accident.
- `bootstrap`: the root app-of-apps may create only `Application` objects in `gitops`.
- `sentinel-apps`: the HR app, only to `development`/`production`, no cluster-scoped kinds, and no
  ResourceQuota/LimitRange/Role/RoleBinding (owned by the platform baseline, stage 10).
- The projects are applied by a platform admin (`make gitops-bootstrap`), not synced: a commit must not be able
  to widen its own boundary. Tested: an Application aimed at `security` is refused (`InvalidSpecError`).

### 5. Releases are commits; rollback is `git revert`
- The image tag per environment lives in `values-dev.yaml` / `values-prod.yaml`. `make release ENV= TAG=` checks
  that the image exists and passes the Trivy gate, commits, publishes and waits. Promotion = a second commit.
- Auto-sync with `selfHeal` and `prune` in both environments: manual drift (kubectl scale, deleting a
  NetworkPolicy) is reverted in seconds (demo step 6). Production auto-sync is acceptable because the gate is
  the commit itself (PR review on GitHub).
- Rollback is a `git revert`, not `argocd app rollback`: the cluster never diverges from Git, and the history shows
  the bad change and its reversal. Demo: a typo'd tag reached production; the old ReplicaSet kept serving
  (maxUnavailable 0 + PDB), and the revert restored it in 4 s with 0 failed requests
  (tests/m7/demo-release-rollback.txt).
- The availability probe in that demo found 2 x 502 during a normal promotion: old pods exited before Traefik
  removed them. Fixed by a `preStop` sleep (5 s), shipped as a Git change; the next restart had 0 errors.
- `Server-Side Apply`, `ApplyOutOfSyncOnly`, `PruneLast`; annotation-based resource tracking, so adopting the M3-M6
  Helm release changed no labels and restarted no pod.
- The CloudNativePG `Cluster` carries `Prune=false,Delete=false`: Argo CD never deletes the database, even if it
  disappears from Git or the Application is deleted. Applications have no resources-finalizer for the same reason.
- `make deploy-dev/prod` now refuse to run once Argo CD owns the app (they would fight selfHeal).

### 6. Access
- UI/API at `https://argocd.localhost:8443` through Traefik with the lab CA; Argo CD itself serves plain HTTP
  inside the cluster (`server.insecure`), reachable only from Traefik (NetworkPolicy).
- Break-glass `admin`: the generated password is moved to `~/.sentinelcloud/argocd/admin.env` (0600) and the
  in-cluster `argocd-initial-admin-secret` is deleted, as the Argo CD docs recommend.
- `exec.enabled: false` (no web terminal into pods), anonymous access off, `policy.default` empty.
- SSO is prepared, not enabled: the realm already has an `argocd` client, and `policy.csv` maps the Keycloak groups
  (platform-admins: all; developers: view + sync dev; security-analysts: read). The blocker is the same as for
  Grafana: Keycloak's issuer is `https://localhost:8443/realms/sentinel` (ADR 0004), and inside a pod `localhost`
  is the pod itself. Fix (planned): a realm hostname that resolves both on the host and in the cluster.

## Consequences
- One more namespace (PSA restricted, quota 3 CPU / 3 GiB limits). The CPU quota is tight: the first install
  hung because limits of all Argo CD pods plus a rolling update exceeded 3 CPU (tests/m7/apply.txt).
- The mirror is a single pod with a 1 GiB volume: if it is lost, `make gitops-push` re-creates it from the
  workstation's repository. Argo CD keeps running the last synced state meanwhile.
- Until GitHub, "review before deploy" is only RBAC on who can push. Branch protection replaces it after the move.
