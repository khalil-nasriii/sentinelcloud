# M10 evidence: demonstration scenarios and documentation checks (2026-12-11)

| File | What it shows | Result |
|---|---|---|
| `demo-1.txt` | `scripts/demo.sh 1`: production API, admin-only audit log | employee 403, hr-admin (password + TOTP) 200, no token 401; the refusal is in the app audit log |
| `demo-2.txt` | `scripts/demo.sh 2`: Trivy gate on the vulnerable demo image; three hardened dry-run pods differing only by image | gate FAILED (as intended); own registry admitted, docker.io refused by `restrict-image-registries`, `:latest` refused by `disallow-latest-tag` |
| `demo-3.txt` | `scripts/demo.sh 3`: attack simulation **after** the INC-2026-12-11-01 fix | shell, key search, memfd run; "no token mounted" (the fix holds) |
| `demo-4.txt` | `scripts/demo.sh 4`: investigation queries | 3 alerts (no API-contact alert any more: no token, no connection), Falco events, exec by admin.pat in the audit log |
| `gitops-repo-dry-run.txt` | `make gitops-repo` in a throwaway worktree | 8 URLs replaced, every file parses |

Scenarios 5 and 6 create commits; their evidence is from M7 and M9 (`docs/demo-script.md` lists the files).

## Failures found while writing M10
1. `make gitops-repo` was broken (never run before): `yq -i` with several files wrote the documents of all of them
   into `projects.yaml` and left the Applications on the old URL; yq also reformatted `values.yaml` (70 lines).
   Found by a dry run in a temporary worktree; replaced by a literal string replacement; re-run is the evidence.
2. `scripts/demo.sh 1` first used `/admin/audit-log` without the `/api/v1` prefix (404 for everyone); the first
   version of scenario 2b used `kubectl run`, which Pod Security refused before Kyverno could show the image rule.
   Both fixed before the runs recorded here.
3. Clock skew: Falco event times can precede the API audit time of the request that caused them by up to ~2 s
   (0.17 s in the incident, 1.7 s in `demo-4.txt`). Documented in the incident record.

## Not done
- No screenshots or video (they must come from a person on a real session: `screenshots/README.md`).
- Mermaid diagrams were not rendered here (no renderer installed offline); GitHub renders them on push.
- No from-scratch rebuild including M7-M9 (needs `make destroy`, which needs the owner's approval).
