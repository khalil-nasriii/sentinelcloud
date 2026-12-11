# Screenshots

**None yet.** Screenshots must come from a real session on the running lab; none were generated or mocked.
Capture these during the demo (docs/demo-script.md), save them here as PNG with the names below, and link them
from the README.

| File | What to capture |
|---|---|
| `01-keycloak-totp.png` | Keycloak login for a manager asking for the authenticator code |
| `02-api-403.png` | terminal: `scripts/demo.sh 1` (403 / 200 / 401) |
| `03-trivy-gate.png` | terminal: `scripts/demo.sh 2`, the gate failing and the Kyverno refusals |
| `04-argocd-apps.png` | Argo CD: the Applications, Synced/Healthy, with the deployed commit |
| `05-argocd-history.png` | Argo CD: history of hr-api-prod showing the bad release and the revert |
| `06-alertmanager.png` | Alertmanager: the Falco alerts under receiver `security` |
| `07-security-dashboard.png` | Grafana *Security investigation*: Falco events and the API audit panel for one incident |
| `08-hr-api-dashboard.png` | Grafana *HR API*: request rate, errors, latency |
| `09-vault-ui.png` | Vault: the database secrets engine with short-lived leases (no secret values visible) |

Before saving: check that no token, password, TOTP seed or unseal key is visible.
