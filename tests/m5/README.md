# M5 evidence: Keycloak, MFA, RBAC and Vault

Raw outputs, not edited. Failed first runs are kept next to the passing runs, with the cause.

| File | What it proves |
|---|---|
| `unit-tests.txt` | HR API unit tests incl. OIDC with a mocked JWKS (wrong iss/aud, expired, unknown/rogue key, alg none, HS256 confusion) |
| `iam.txt` | live MFA matrix, token properties, role matrix in prod and dev, refused tokens, brute-force lockout (`iam.sh`) |
| `iam-first-run.txt` | first run, 41/46: two failed logins < 1 s apart triggered Keycloak's quick-login lockout (60 s), so the next 5 MFA logins were refused. Protection working; the test now waits 2 s between attempts |
| `vault.txt` | server state, least privilege, dynamic credential TTL/revocation/expiry, app across a rotation, audit, sealed after restart (`vault.sh`) |
| `vault-first-run.txt`, `vault-second-run.txt` | failed runs: lease revocation used `REASSIGN OWNED`, refused by PostgreSQL 16+ for a role's creator, so revoked logins kept working; audit checks ran after the restart had emptied the log; the API token expired during a long loop. All three fixed |
| `developer-secrets.txt` | the M4 gap "developers can read Secrets in development" is closed: RBAC + Kyverno, real exec refused |
| `regression.txt` | M3/M4 suites after M5, offline policy tests, realm drift check |
| `tofu-plan-*.txt` | second plans show no changes (idempotent configuration) |
| `ram.txt` | memory per node and per new workload |
| `deploy-*.txt`, `tofu-apply-rbac.txt`, `policies-apply.txt` | deployment and apply logs |

Run: `make test-m5` (needs `make ca`, the users file in `~/.sentinelcloud/keycloak/` and an unsealed Vault).
