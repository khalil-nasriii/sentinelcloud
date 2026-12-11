# Final run, 2026-12-11 (HEAD b857fe9)

Everything ran against the live lab. Raw output of each suite is in this folder; screenshots are in `screenshots/`.

| Suite | Exit code | Duration | Result |
|---|---|---|---|
| m3-e2e-dev | 0 | 1s | SUMMARY: 15 passed, 0 failed |
| m3-e2e-prod | 0 | 1s | SUMMARY: 15 passed, 0 failed |
| m3-persistence-dev | 0 | 51s | passed (no counter; exit code is the check) |
| m4-persistence-prod | 0 | 31s | passed (no counter; exit code is the check) |
| m4-kyverno-test | 0 | 0s | Test Summary: 44 tests passed and 0 tests failed |
| m4-admission | 0 | 4s | SUMMARY: 12 passed, 0 failed |
| m4-netpol | 0 | 17s | SUMMARY: 15 passed, 0 failed |
| m4-rbac-matrix | 0 | 7s | SUMMARY: 38 passed, 0 failed |
| m5-iam | 0 | 39s | SUMMARY: 46 passed, 0 failed |
| m5-vault | 0 | 215s | SUMMARY: 33 passed, 0 failed |
| m5-kubectl-oidc | 0 | 319s | SUMMARY: 25 passed, 0 failed |
| m5-netpol | 0 | 9s | SUMMARY: 12 passed, 0 failed |
| m5-developer-secrets | 0 | 3s | SUMMARY: 14 passed, 0 failed |
| m7-gitops | 0 | 18s | == result: 43 passed, 0 failed |
| m8-rules | 0 | 1s | passed (no counter; exit code is the check) |
| m8-netpol | 0 | 55s | == result: 23 passed, 0 failed |
| m9-rules | 0 | 1s | passed (no counter; exit code is the check) |
| m9-runtime | 0 | 118s | == result: 36 passed, 0 failed |
| m9-token-policy | 0 | 2s | == result: 7 passed, 0 failed |
| m9-breakglass | 0 | 36s | == result: 8 passed, 0 failed |
| image-signatures | 0 | 14s | == result: 11 passed, 0 failed |
| github-state | 0 | 3s | result: success |
| demo-1 | 0 | 1s | passed (no counter; exit code is the check) |
| demo-2 | 0 | 4s | passed (no counter; exit code is the check) |
| demo-3 | 0 | 2s | passed (no counter; exit code is the check) |
| demo-4 | 0 | 19s | passed (no counter; exit code is the check) |

Demo scenarios (scripts/demo.sh): see demo-1.txt to demo-4.txt. Scenario 3 START: 2026-12-11T23:35:07Z.

## Found while taking screenshots (not caught by the suites)

1. **HR dev API page is blank in a browser.** `https://hr-dev.localhost:8443/docs` answers 200, but FastAPI's Swagger UI loads
   its JavaScript and CSS from cdn.jsdelivr.net and the app's own Content-Security-Policy (`default-src 'none'`) blocks them.
   Screenshot: `04-hr-dev-api-docs-BLANK.png`. Fix: serve the Swagger UI files from the app itself, with a CSP for `/docs` only.
2. **Keycloak account page fails after login.** Password and TOTP are accepted, then the account console shows
   "Something went wrong": the account REST API answers 401 because the demo users do not have the realm default role
   `default-roles-sentinel` (`view-profile`, `manage-account`). `scripts/keycloak-users.py` creates users with only their
   business roles. Screenshot: `09-keycloak-account-page-ERROR-after-mfa.png`. The MFA prompt itself works (`08-…`).

## Screenshots

Taken with headless Microsoft Edge (Playwright), TLS verified through the Windows trust store, where the owner installed
the lab root CA. Logins were typed from the lab's credential files; no password or code is visible in any image.

- `01-hr-prod-root-to-healthz.png`
- `02-hr-prod-api-without-login-401.png`
- `03-hr-prod-docs-hidden-404.png`
- `04-hr-dev-api-docs-BLANK.png`
- `05-keycloak-admin-login.png`
- `06-keycloak-admin-sentinel-users.png`
- `07-keycloak-account-login.png`
- `08-keycloak-mfa-totp-prompt-bob-manager.png`
- `09-keycloak-account-page-ERROR-after-mfa.png`
- `10-grafana-login.png`
- `11-grafana-hr-api.png`
- `12-grafana-security-investigation.png`
- `13-grafana-alerts.png`
- `14-argocd-login.png`
- `15-argocd-applications-synced-healthy.png`
- `16-argocd-hr-api-prod-tree.png`
- `17-github-actions-ci-green.png`
- `18-github-repository.png`
