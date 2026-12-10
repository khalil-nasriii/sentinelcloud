# Identity and access (M5)

Keycloak 26.8.2 in the `identity` namespace, realm **sentinel**, browser URL **https://auth.localhost:8443**
(lab CA certificate, see `make ca`). Production mode, own PostgreSQL (CloudNativePG `keycloak-db`), scheduled on
agent nodes only. Configuration is code: `infrastructure/opentofu/40-realm` (`make realm`, drift check `make realm-plan`).

## Who is who

| Realm role | Gives | MFA | Synthetic users |
|---|---|---|---|
| `employee` | own HR record and leave | no | alice.employee, carol.employee |
| `manager` (includes employee) | direct reports (no salaries), leave decisions | **TOTP** | bob.manager, dave.manager |
| `hr-admin` (includes employee) | everything in the HR app, salaries, audit log | **TOTP** | hr.admin |
| `security-analyst` | security views (Kubernetes group below); no HR data | **TOTP** | sam.analyst |

| Group | Realm roles | Kubernetes RBAC group (M4) |
|---|---|---|
| developers | employee | `sentinel:developers` |
| security-analysts | security-analyst | `sentinel:security-analysts` |
| platform-admins | mfa-required | `sentinel:platform-admins` (break-glass) |

Users are provisioned by `scripts/keycloak-users.py` (idempotent). Their random passwords and TOTP seeds exist
only in `~/.sentinelcloud/keycloak/users.json` (mode 0600). All are `@example.com`, all data is synthetic.

## MFA: one rule, one place
`manager`, `hr-admin` and `security-analyst` are composite roles that include a marker role `mfa-required`.
Both login flows end in a **conditional** step: *Condition – user role = mfa-required* → *OTP* REQUIRED.

```
browser-conditional-otp                     direct-grant-conditional-otp (test client only)
├─ Cookie                     ALTERNATIVE   ├─ Username                REQUIRED
└─ forms                      ALTERNATIVE   ├─ Password                REQUIRED
   ├─ Username + password     REQUIRED      └─ conditional OTP step    CONDITIONAL
   └─ conditional OTP step    CONDITIONAL      ├─ role = mfa-required  REQUIRED (condition)
      ├─ role = mfa-required  REQUIRED         └─ OTP ("totp" param)   REQUIRED
      └─ OTP form             REQUIRED
```
A person with an MFA role but no authenticator is sent to *Configure OTP* at first browser login. Employees and
developers log in with a password only. TOTP: SHA-1, 6 digits, 30 s (what every authenticator app supports);
a code cannot be used twice.

## Login policy
| Setting | Value | Why |
|---|---|---|
| Access token lifetime | 5 min | a bearer token is a credential; a stolen one is useful for minutes |
| SSO idle / max | 30 min / 8 h | a working day, re-authenticate after a break |
| Refresh tokens | single use (rotation) | a replayed refresh token is detected |
| Password policy | ≥12 chars, upper, lower, digit, special, not username/e-mail, history 3 | |
| Brute force | 5 failures → lockout growing from 60 s to 15 min; 2 failures < 1 s apart → 60 s | stops online guessing without letting an attacker lock people out forever |
| Registration, password reset by e-mail | off | no self-service in the lab (no mail server) |
| Events | login and admin events, 7 days | for the security analyst; shipped to Loki in M8 |

## Clients
| Client | Type | Flow | Used by |
|---|---|---|---|
| `hr-api` | confidential, no flows | none (audience only) | tokens for the API carry `aud: hr-api` |
| `hr-web` | public | Authorization Code + **PKCE S256** | browser front-ends of hr.localhost / hr-dev.localhost |
| `hr-test-cli` | public | password grant (+ `totp`) | **lab tests only** (`tests/m5`); would not exist in a production realm |
| `kubernetes` | public | Authorization Code + PKCE, `groups` claim, `aud: kubernetes` | kubelogin, once the API server trusts the realm (pending) |
| `grafana`, `argocd` | confidential | Authorization Code + PKCE, `groups` claim | M8 / M7 single sign-on (defined, not used yet) |

## How the HR API checks a token
```mermaid
sequenceDiagram
    autonumber
    participant U as User (browser)
    participant T as Traefik (TLS)
    participant K as Keycloak (identity ns)
    participant A as hr-api (production ns)
    U->>T: GET https://auth.localhost:8443/... (code flow + PKCE)
    T->>K: forward
    K-->>U: login form, then OTP form if role needs MFA
    U->>K: password (+ TOTP)
    K-->>U: access token (RS256, iss=https://auth.localhost:8443/realms/sentinel, aud=hr-api, exp=5 min)
    U->>T: GET https://hr.localhost:8443/api/v1/... Authorization: Bearer <token>
    T->>A: forward (X-Forwarded-For trusted from the pod network only)
    A->>K: GET http://keycloak.identity.svc:8080/.../certs (JWKS, cached 5 min; NetworkPolicy allows only this)
    A->>A: verify signature (RS256 only), iss, aud, exp, iat, sub; map realm_access.roles
    A-->>U: 200, or 401 (bad token) / 403 (role) + audit log entry
```
The API never trusts headers for identity and never accepts `alg: none` or HS256 (unit tests cover both, plus
wrong issuer, wrong audience, expiry, unknown and rogue keys). The `dev-jwt` mode stays for unit tests and is
refused in production by the app and by the chart. Both deployed environments use Keycloak.

## kubectl login with Keycloak: prepared, pending decision
The `kubernetes` client and the claim mapping are ready (`infrastructure/k3d/oidc/authentication-config.yaml`).
The API server reads that file only if it is started with `--authentication-config` and can reach Keycloak,
which means changing the k3d cluster definition (a volume, a server argument and a host alias). k3d applies
those only when the cluster is **re-created**, and re-creating the cluster deletes its data. That needs the
owner's approval, so it is not applied. Until then, people use the M4 short-lived client certificates.

## Operations
| Task | Command |
|---|---|
| Deploy Keycloak (and Vault) | `make keycloak-image identity` |
| Apply realm changes, add missing users | `make realm` |
| Drift check (exit 0 = clean) | `make realm-plan` |
| Admin console | https://auth.localhost:8443/admin (bootstrap admin in `~/.sentinelcloud/keycloak/bootstrap-admin.env`) |
| Unlock a user | admin console → Users → user → *Brute force: unlock*, or the admin API (see `tests/m5/iam.sh`) |
