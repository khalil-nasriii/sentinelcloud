# Full rebuild from scratch, M1-M9 (2026-12-11)

Approved by the owner (decision card, 20:22Z). Commit `30e36f8`, Argo CD source = GitHub. Nothing below is edited by
hand except the `###` comment lines.

## What was done
1. `make destroy` (3 min 41 s): OpenTofu destroyed stages 20, 10, 00; the cluster and its volumes are gone. The
   identity and stage 30-80 state that described the old cluster was **moved** to dated archive folders
   (`.state/archive-20261211-213352`, `~/.sentinelcloud/archive-20261211-213352`), not deleted.
2. `make lab` (14 min 20 s, no manual step): cluster, baseline, platform, CA, Kyverno policies, images,
   Keycloak + Vault, realm and users, Vault init + unseal (new keys), apps + Vault config, seed data, personas,
   observability, Argo CD **installed straight from GitHub**, Falco + audit shipper. Per-stage times:
   [`rebuild.txt`](rebuild.txt). The full log stays outside the repository (`~/.sentinelcloud/logs/`), because
   it prints where generated credentials are stored.
3. Every live suite, against the new cluster: [`suites.txt`](suites.txt), one output file per suite.

## Results
| Suite | Result |
|---|---|
| M3 e2e dev / prod | 15/15, 15/15 |
| M3 persistence dev, M4 persistence prod | pass, pass |
| M4 Kyverno offline tests / admission / NetworkPolicies / RBAC matrix | 44/44, 12/12, 15/15, 38/38 |
| M5 IAM / Vault / kubectl OIDC / NetworkPolicies / developer secrets | 46/46, 33/33, 25/25, 12/12, 14/14 |
| M7 GitOps (GitHub source) | 43/43 |
| M8 rules (promtool) / NetworkPolicies + monitoring | pass, 23/23 |
| M9 rules (promtool + Falco validation) | pass |
| M9 runtime | **first run 33/36** ([kept](m9-runtime-first-run.txt)), **after a test fix 36/36** ([`m9-runtime.txt`](m9-runtime.txt)) |
| M9 token policy / break-glass alert | 7/7, 8/8 |

All four Argo CD Applications Synced/Healthy at `30e36f8` from GitHub; 41 pods Running ([`after.txt`](after.txt)).

## The one failure, and the fix
`tests/m9/runtime.sh` was written for the target **before** the INC-2026-12-11-01 fix: its step 4 read the pod's
token and called the API, and three checks expected that (Falco "Contact K8S API Server", the alert, the 403 in the
audit log). The rebuilt target is the remediated one: no token, no API route. The simulation stopped at "no token
mounted" and never tried to connect, so those three checks failed. That is the fix working, not a detection gap,
but the test had to say so instead of failing:
- `attack-sim.sh` step 4 now tries anonymously when there is no token (an intruder would still try). Falco
  detects the connection attempt, which the NetworkPolicy blocks.
- `runtime.sh` checks, for a remediated target, that **no** request from its ServiceAccount reached the API; for an
  unremediated one it still expects the recorded 403.

## RAM after the rebuild
WSL 6996 MiB used (before: 7368 MiB); nodes server-0 2.9 GiB, agent-0 2.8 GiB, agent-1 3.1 GiB of 4 GiB.
Before/after: [`before.txt`](before.txt), [`after.txt`](after.txt).

## Not covered
`make bootstrap` (the Ansible toolchain install needs your sudo password) was not re-run: the toolchain on the PC was
reused. Images were partly cached in Docker (a cold machine downloads more). `make ci` was not re-run here; CI ran
on GitHub for the same code.
