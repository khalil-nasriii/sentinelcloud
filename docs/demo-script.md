# Demonstration script: the six scenarios

For a live demo or a recording. Each scenario lists what to say, what to run, what you should see, and the
evidence from a real run. Scenarios 1 to 4 are automated in `scripts/demo.sh` (read-only, except the harmless
commands of scenario 3 inside the isolated lab pod). Scenarios 5 and 6 create commits, so they are step by step.

**Before you start** (lab running, ~7 GB RAM in WSL): `make status`; if Vault was restarted, `make vault-unseal`;
`make gitops-status` shows all Applications Synced/Healthy. Open in the Windows browser (trust the lab CA once:
`make ca`): Grafana https://grafana.localhost:8443, Argo CD https://argocd.localhost:8443, Keycloak
https://localhost:8443 (redirects to the admin console), HR dev https://hr-dev.localhost:8443 (redirects to `/docs`).
All URLs and where each login is stored: README, "Installation".
Time needed: about 15 minutes.

| # | Scenario | Command | Evidence (real run) |
|---|---|---|---|
| 1 | Employee denied an admin-only resource | `scripts/demo.sh 1` | `tests/m10/demo-1.txt`, `tests/m5/iam.txt` |
| 2 | Vulnerable image rejected | `scripts/demo.sh 2` | `tests/m10/demo-2.txt`, `tests/m6/gate-vulnerable-demo.txt`, `tests/m4/admission.txt` |
| 3 | Suspicious activity raises an alert | `scripts/demo.sh 3` | `tests/m10/demo-3.txt`, `tests/m9/runtime-second-run.txt` |
| 4 | Analyst investigates | `scripts/demo.sh 4 <start>` + Grafana | `tests/m10/demo-4.txt`, `incident-response/incidents/INC-2026-12-11-01.md` |
| 5 | Security fix committed, scanned, deployed by GitOps | `make release` (below) | `tests/m7/security-fix-build.txt`, `tests/m7/demo-release-rollback.txt` steps 1-3 and 8 |
| 6 | Rollback and recovery | `git revert` + `make gitops-push` (below) | `tests/m7/demo-release-rollback.txt` steps 4-7 |

## 1. Employee denied an administrator-only resource
*Say:* identity is Keycloak; the API checks the token's roles itself; every refusal is audited.
```bash
scripts/demo.sh 1
```
*Expect:* `alice.employee -> HTTP 403`, `hr.admin -> HTTP 200` (hr.admin logged in with password **and** TOTP),
`no token -> HTTP 401`, and the audit record:
`{"actor":"alice.employee","roles":["employee"],"action":"audit.read","outcome":"denied","status":403,"reason":"requires one of ['hr-admin']"}`.
In Grafana, *Security investigation* -> "Refused requests by actor and resource" shows the same refusal.
Optional, in the browser: log in at https://localhost:8443/realms/sentinel/account/ as `bob.manager` to show the
TOTP prompt (password and TOTP seed in `~/.sentinelcloud/keycloak/users.json`). The HR app itself is an API:
https://hr-dev.localhost:8443 opens its interactive page (`/docs`), https://hr.localhost:8443 its health check.

## 2. Vulnerable test image rejected
*Say:* two independent layers. CI's Trivy gate fails the build; even if someone bypasses CI, Kyverno refuses
images from unapproved registries and mutable tags at admission.
```bash
scripts/demo.sh 2
```
*Expect:* `GATE FAILED: sentinel-gate-demo:vulnerable (exit 1)` (fixable HIGH findings in jinja2/urllib3/setuptools),
then four dry-run pods that differ only by image: the CI-signed GHCR image by digest **ADMITTED**; the same code
built locally **REFUSED** by `verify-image-signatures-production` (no signature, no digest);
`docker.io/library/python` **REFUSED** by `restrict-image-registries`; `:latest` **REFUSED** by `disallow-latest-tag`.
Wrong-signer refusal: `tests/github/image-signatures.sh` (a copy of the policy that trusts another branch).

## 3. Controlled suspicious activity triggers an alert
*Say:* Falco watches syscalls with eBPF on every node. The target is an isolated pod (`sec-lab`, restricted
Pod Security, default-deny network); the commands are harmless.
```bash
scripts/demo.sh 3          # note the start=... value
```
*Expect:* five steps run as uid 10001: shell, key search, refused `/etc/shadow`, API token attempt (after the
INC-2026-12-11-01 fix the pod has no token: "no token mounted"), memfd execution. About 50 seconds later
Alertmanager shows FalcoCriticalEvent (fileless execution), FalcoSecurityEvent (key search) and
FalcoShellInContainer, routed to `security`.

## 4. The analyst investigates
*Say:* alert -> what happened in the container (Falco) -> who did it (API audit log) -> blast radius.
```bash
scripts/demo.sh 4 <start>
```
In Grafana, *SentinelCloud / Security investigation*: "Firing alerts", "Falco matches by rule", "Falco events"
(pod, node, command, user id), "Kubernetes API audit" (exec by `admin.pat`, group `sentinel:platform-admins`).
*Expect:* the same events in both places; the audit log names the person behind the shell.
Walk through the incident record [INC-2026-12-11-01](../incident-response/incidents/INC-2026-12-11-01.md).

## 5. A security fix is committed, scanned and deployed through GitOps
*Say:* nobody runs `kubectl apply` against production; a release is a commit that Argo CD applies.
Two versions of this exist in the evidence:
- **Image fix** (M7): commit `06956de` (security headers, request-ID validation), `make test`, `make build push`,
  then `make release ENV=dev TAG=<sha>` and `make release ENV=prod TAG=<sha>`. `release` runs the Trivy gate,
  commits the new tag to `gitops/`, pushes to Argo CD's source and waits for the rollout
  (`tests/m7/demo-release-rollback.txt`).
- **Configuration fix** (M9): the incident remediation, commit `41dbe60`, synced in 3 s, NetworkPolicy pruned
  (`tests/m9/incident-INC-2026-12-11-01.txt`).

Live, with the current image (no code change needed):
```bash
git log --oneline -3 -- gitops/            # what is deployed, and by which commit
make release ENV=dev TAG=$(git log -1 --format=%h --abbrev=12 -- applications/hr-api ':!applications/hr-api/chart')
make gitops-status
```
*Expect:* gate passed, a `release(dev)` commit (or "already at this tag"), Synced/Healthy. Show the commit in
the Argo CD UI (History and rollback).

## 6. Rollback and recovery
*Say:* the rollback is `git revert`, reviewed like any change; Argo CD also reverts manual drift.
```bash
# a bad release: a tag that does not exist
yq -i '.image.tag = "doesnotexist"' applications/hr-api/chart/values-dev.yaml   # same edit make release does
git commit -qam "release(dev): hr-api doesnotexist (BAD: demo)" && make gitops-push
kubectl -n development get pods -w          # new pod ImagePullBackOff; the old pod keeps serving
git revert --no-edit HEAD && make gitops-push   # recovered in seconds (4 s in the evidence)
# drift: Argo CD puts it back
kubectl -n development scale deploy hr-api --replicas=3; sleep 5; kubectl -n development get deploy hr-api
```
*Expect:* as in `tests/m7/demo-release-rollback.txt` (done there on production, commits `665487e` and `451686c`):
the old pods kept serving during the bad release, recovery 4 s after the revert with 18 of 18 probe requests
answered 200,
scale reverted in ~1 s, a deleted NetworkPolicy recreated in ~2 s.
Platform recovery beyond the application: `make down` / `make start` keep all data; `make lab` rebuilds the whole
lab from the repository (tests/m5-rebuild); Vault needs `make vault-unseal` after a restart (by design).

## Recording checklist (not done yet)
No screenshots or video exist in the repository; they must come from a real session. Suggested captures are in
[`screenshots/README.md`](../screenshots/README.md).
