# HR application (M3)

A deliberately small FastAPI service. The platform around it is the point.
All data is **synthetic** (Faker, fixed seed) and all emails use `@example.com`.

## Architecture
```mermaid
flowchart LR
  U[Browser / curl<br/>127.0.0.1:8443] -->|TLS, lab CA| T[Traefik ingress]
  T -->|/api /healthz /readyz| A[hr-api pods<br/>non-root, read-only FS]
  A -->|SQL, credentials from CNPG Secret| P[(PostgreSQL 18<br/>CloudNativePG)]
  A -->|JSON logs| L[stdout → Loki in M8]
  CM[cert-manager<br/>sentinel-ca] -.issues cert.-> T
```

## Roles and permissions (enforced in code, tested in `tests/test_api.py` and `tests/m3/e2e.sh`)
| Action | employee | manager | hr-admin |
|--------|:--:|:--:|:--:|
| Read own profile (incl. own salary) | ✅ | ✅ | ✅ |
| List employees | ❌ 403 | direct reports only, **no salaries** | all, with salaries |
| Read a colleague | ❌ 403 | direct reports only | ✅ |
| Change a salary | ❌ | ❌ | ✅ (not their own: separation of duties) |
| Create / delete employees | ❌ | ❌ | ✅ |
| Request leave | ✅ own | ✅ own | ✅ own |
| Decide leave | ❌ | direct reports, never own | ✅, never own |
| Read the audit log (`/api/v1/admin/audit-log`) | ❌ 403 | ❌ 403 | ✅ |

## Authentication
The API trusts **only signed JWTs** (RS256, with issuer, audience and expiry checked; `alg=none` and unknown
keys are rejected). It never trusts identity headers. Roles are read from the Keycloak claim layout
`realm_access.roles`.

| Mode | Where | How |
|------|-------|-----|
| `dev-jwt` | development namespace only (until M5) | Tokens are signed by a dev key pair in `~/.sentinelcloud/dev-issuer/`, outside Git. The cluster only receives the public key. `make token USER=alice.employee ROLES=employee` |
| `oidc` | production (enforced) | Keycloak JWKS (M5). Until then, production refuses every API call with 401. |

Two guard rails stop `dev-jwt` from ever reaching production: the Helm chart fails to render, and the app
refuses to start if `HR_ENV=production` is combined with any other auth mode.

## Audit trail
Every denial (401/403) and every privileged action (salary change, create/delete, leave decision,
audit-log read) is:
1. inserted into `audit_log`. A PostgreSQL trigger blocks `UPDATE`, `DELETE` and `TRUNCATE`, even for the superuser.
2. logged to stdout as one JSON line (`"event": "audit"`), ready for Loki.
3. counted in Prometheus metrics (`hr_authz_denials_total`, `hr_privileged_actions_total`).

## Operating it
```bash
make test                      # ruff + pytest in the pinned Python image
make push                      # build the runtime image (tag = last commit that changed the app) and push to 127.0.0.1:5001
make dev-issuer                # once: create the dev JWT key pair outside the repo
make deploy-dev                # hr-dev.localhost, dev-jwt auth, seeded
make deploy-prod               # hr.localhost, OIDC only, 2 replicas + PodDisruptionBudget
make seed ENV=prod             # optional synthetic data in production
make ca                        # export the lab root CA public cert to ~/.sentinelcloud/sentinel-root-ca.crt
tests/m3/e2e.sh                # end-to-end checks through the real ingress
```

## Trusting the lab CA on Windows (optional, not done automatically)
Browsers on Windows will warn about `https://hr-dev.localhost:8443` until the lab root CA is trusted.
To trust it **for your user only** (not machine-wide), run this in PowerShell after `make ca`:
```powershell
Import-Certificate -FilePath \\wsl.localhost\Ubuntu-24.04\home\nasri\.sentinelcloud\sentinel-root-ca.crt -CertStoreLocation Cert:\CurrentUser\Root
```
Remove it again with `certmgr.msc` → Trusted Root Certification Authorities → *SentinelCloud Lab Root CA*.
Its private key stays inside the cluster. If you run `make destroy`, a new CA is generated and you need to re-import it.

## Known temporary state
- Database credentials live in the CNPG-generated Secret `hr-db-app`. They move to Vault (dynamic credentials) in M5.
- ~~No NetworkPolicies; X-Forwarded-For trusted from any peer~~: fixed in M4. Only Traefik can connect,
  and X-Forwarded-For is trusted only from the pod network (`proxy.trustedCIDRs`).
- The audit `client` field shows the Traefik/svclb address, not the end-user IP.
