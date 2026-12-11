# M7 evidence: GitOps with Argo CD (2026-12-11)

Guide: [docs/gitops.md](../../docs/gitops.md). Decisions: [ADR 0007](../../docs/adr/0007-gitops.md).
GitHub was not available (no login on this machine), so Argo CD reads an in-cluster, read-only mirror of the local
repository. Switching to GitHub is `make gitops-repo URL=...` (docs/gitops.md).

| File | What it shows | Result |
|------|---------------|--------|
| `ram.txt` | RAM before M7 and after (docker stats, WSL, kubectl top, gitops quota) | gitops pods ~225 MiB; WSL +1.1 GiB |
| `apply.txt` | stage 10 + stage 70 apply, **3 failed attempts** and their fixes | final plan: no changes |
| `mirror-image.txt` | own git-mirror image after `apk upgrade` | Trivy gate PASSED (first build FAILED, see apply.txt) |
| `adoption.txt` | Argo CD takes over the M3-M6 Helm release | Synced/Healthy in 18 s, no pod restarted |
| `gitops-first-run.txt` | `tests/m7/gitops.sh` right after adoption | 40 passed, 0 failed |
| `security-fix-build.txt` | security fix commit, 52 unit tests, image build, Trivy gate | PASSED, tag 06956de77e3d |
| `demo-release-rollback.txt` | release to dev, promotion to prod (availability probe), bad commit, `git revert`, drift, preStop fix | see below |
| `apply-stage60.txt` | Prometheus egress to Argo CD metrics | applied |
| `regression-m8.txt` | M8 suite with M7 in place (now includes the 3 Argo CD targets) | 23 passed, 0 failed |
| `gitops-final.txt` | `tests/m7/gitops.sh` at the end | 40 passed, 0 failed |

## What the 40 checks cover (`gitops.sh`)
- **Mirror**: holds exactly local `main`; the repo-server reads it; an anonymous `git push` over git:// is refused;
  force-push (history rewrite) and branch deletion are refused; developers and analysts cannot push (no
  `pods/exec` in gitops), platform admins can.
- **NetworkPolicies**: only the repo-server reaches the mirror; Argo CD's server/repo-server are not reachable
  from app namespaces; the repo-server has no internet and no Kubernetes API.
- **Argo CD's Kubernetes rights**: can change deployments in development/production; cannot touch security
  (Vault), identity (Keycloak), kube-system, namespaces, ClusterRoleBindings or nodes; the UI's account is
  read-only; no ClusterRoleBinding for any Argo CD account.
- **Project boundary**: an Application aimed at `security` is refused (`InvalidSpecError`); `default` is locked.
- **Access**: HTTPS through Traefik, 401 without login, break-glass login works (password read from the 0600
  file into curl's stdin, never argv), the API lists the three Applications (four since M9 added `sec-lab`;
  the check was updated then).
- **State**: all three apps Synced/Healthy at the checked-out commit, each namespace runs the tag from its values
  file, resources carry Argo CD's tracking annotation, the database is `Prune=false,Delete=false`.

## Demo timeline (`demo-release-rollback.txt`)
| Step | Result |
|------|--------|
| 1. before | a forged `X-Request-ID: forged", "actor": "hr.admin` is echoed back; no CSP/HSTS/XFO |
| 2. `make release ENV=dev` | gate passed, synced +3 s, rolled out +28 s |
| 3. `make release ENV=prod` | synced +4 s, rolled out +21 s; probe: 51 x 200, **2 x 502** |
| 4. bad commit (tag typo) | Argo CD syncs; new pod `ImagePullBackOff`; old pods keep serving |
| 5. `git revert` | recovered in **4 s**, probe 18 x 200, 0 errors |
| 6. drift | `kubectl scale` to 5 reverted in 1 s; deleted NetworkPolicy recreated in 2 s |
| 7. preStop fix via Git | rollout of the fix: 2 dropped (old pods); next restart: **53 x 200, 0 errors** |
| 8. re-check | both environments return all hardening headers and replace the forged request ID |

## Failures on the way (kept, not hidden)
1. **`alpine/git` has no `git daemon`**: CrashLoopBackOff. Built our own image (Alpine + git-daemon).
2. **Our own Trivy gate blocked that image**: 7 fixable HIGH in Alpine base packages. Added `apk upgrade`.
3. **Argo CD install hung**: limits.cpu of all pods > the 3-CPU quota; the controller pod was refused. Repo-server
   limit 1 -> 500m. The failed Helm release then blocked a re-install ("cannot re-use a name"); fixed with
   `tofu import` + upgrade, no uninstall.
4. **Demo script bug**: `git revert -q` is not a valid option, so the first rollback attempt did nothing; production
   stayed on the bad commit, served by the old pods, until the corrected step ran (both outputs kept).
5. **Step 2's header check got an empty reply**: it ran within a second of the rollout, the same Traefik endpoint
   race as the 502s; re-checked in step 8.
6. **M8 regression first run: 2 failures**. Stage 60 had not been re-applied after adding the Argo CD scrape
   egress (3 targets DOWN), and the Loki check depended on someone having been refused in the last 30 minutes.
   Applied stage 60; the test now makes its own refused request. Re-run: 23/23.
