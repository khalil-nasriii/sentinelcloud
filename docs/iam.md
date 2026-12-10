# Identity and access (M5)

Keycloak 26.8.2 in the `identity` namespace, realm **sentinel**, browser URL and token issuer **https://localhost:8443** (see *Why localhost* below)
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
| `kubernetes` | public | Authorization Code + PKCE, `groups` claim, `aud: kubernetes` | `kubectl` through kubelogin (the API server trusts the realm, see below) |
| `grafana`, `argocd` | confidential | Authorization Code + PKCE, `groups` claim | M8 / M7 single sign-on (defined, not used yet) |

## How the HR API checks a token
```mermaid
sequenceDiagram
    autonumber
    participant U as User (browser)
    participant T as Traefik (TLS)
    participant K as Keycloak (identity ns)
    participant A as hr-api (production ns)
    U->>T: GET https://localhost:8443/realms/sentinel/... (code flow + PKCE)
    T->>K: forward
    K-->>U: login form, then OTP form if role needs MFA
    U->>K: password (+ TOTP)
    K-->>U: access token (RS256, iss=https://localhost:8443/realms/sentinel, aud=hr-api, exp=5 min)
    U->>T: GET https://hr.localhost:8443/api/v1/... Authorization: Bearer <token>
    T->>A: forward (X-Forwarded-For trusted from the pod network only)
    A->>K: GET http://keycloak.identity.svc:8080/.../certs (JWKS, cached 5 min; NetworkPolicy allows only this)
    A->>A: verify signature (RS256 only), iss, aud, exp, iat, sub; map realm_access.roles
    A-->>U: 200, or 401 (bad token) / 403 (role) + audit log entry
```
The API never trusts headers for identity and never accepts `alg: none` or HS256 (unit tests cover both, plus
wrong issuer, wrong audience, expiry, unknown and rogue keys). The `dev-jwt` mode stays for unit tests and is
refused in production by the app and by the chart. Both deployed environments use Keycloak.

## kubectl login with Keycloak (since the M5 rebuild)
The API server validates Keycloak tokens itself, through a **structured AuthenticationConfiguration**
(`infrastructure/k3d/apiserver/authentication-config.yaml.tpl`, GA in Kubernetes 1.34). People use kubelogin:

```bash
make personas                                   # writes ~/.sentinelcloud/personas/<user>.oidc.kubeconfig
kubectl --kubeconfig ~/.sentinelcloud/personas/dana.dev.oidc.kubeconfig get pods -n development
# -> the browser opens the Keycloak login (password; TOTP for analysts and admins), then kubectl continues
```

| Setting | Value | Why |
|---|---|---|
| Client | `kubernetes` (public, Authorization Code + PKCE S256, redirect http://localhost:8000) | no secret on laptops; PKCE stops code interception |
| Token used | the ID token, `aud: kubernetes`, 5 minutes | kubelogin refreshes it silently with the refresh token, until the SSO session ends (30 min idle / 8 h) |
| Accepted only if | signature by the realm key, `iss`, `aud`, `exp`, and `azp == kubernetes` (CEL rule) | a token issued to another client (e.g. for the HR API) is refused |
| User name | `oidc:` + `preferred_username` (e.g. `oidc:dana.dev`) | the prefix can never collide with a certificate or system user |
| Groups | `sentinel:` + Keycloak group (`developers` -> `sentinel:developers`) | the M4 RoleBindings did not change at all |
| Refused | user names or groups starting with `system:` | a token can never claim a system identity |

**Break-glass:** one client certificate remains, `BREAKGLASS-admin.pat.kubeconfig` (platform-admins, 7 days),
for when Keycloak is down. Developer and analyst certificates no longer exist.

### How the API server reaches Keycloak
```mermaid
sequenceDiagram
    autonumber
    participant K as kubectl + kubelogin (WSL)
    participant KC as Keycloak (via Traefik, https://localhost:8443)
    participant A as kube-apiserver (server node)
    participant G as auth.sentinel.internal = 10.43.0.250 (Service -> Traefik :443)
    K->>KC: browser login (code + PKCE), password, TOTP if required
    KC-->>K: ID token (iss https://localhost:8443/realms/sentinel, aud kubernetes)
    K->>A: request with Bearer ID token
    A->>G: (cached) GET /realms/sentinel/.well-known/openid-configuration, then the JWKS
    G-->>A: keys (TLS: lab CA from ~/.sentinelcloud/apiserver/authentication-config.yaml)
    A->>A: verify, map user/groups, RBAC, audit log
```
- Inside the server node, `localhost:8443` is the node itself, so the configuration separates the **issuer**
  (`url`, must equal the token's `iss`) from the **discoveryURL** (`https://auth.sentinel.internal/...`).
- `auth.sentinel.internal` is a k3d host alias (`infrastructure/k3d/sentinel.yaml`) to **10.43.0.250**, a fixed
  ClusterIP on Service `kube-system/sentinel-auth-gateway` that points at Traefik's HTTPS port. The IP is in the
  low band of the service range that Kubernetes never assigns automatically, so it cannot collide.
- Keycloak answers back-channel requests with URLs for the host it was asked on (`KC_HOSTNAME_BACKCHANNEL_DYNAMIC`),
  so the key URL in the discovery document also uses `auth.sentinel.internal`.
- The lab CA only exists after cert-manager has created it. The cluster therefore starts with the file
  without a CA; `make ca` adds it, and the API server reloads the file by itself (no restart).

### Why the issuer is `localhost`, not `auth.localhost`
Browsers resolve every `*.localhost` name to 127.0.0.1, but WSL (and Go programs such as kubectl and
kubelogin) do not: making `auth.localhost` resolvable would need a hosts-file change on Windows or in WSL.
`localhost` resolves everywhere without touching the machine, so it is the token issuer. The HR apps keep
`hr.localhost` / `hr-dev.localhost` (only browsers and the tests use those).

## Operations
| Task | Command |
|---|---|
| Deploy Keycloak (and Vault) | `make keycloak-image identity` |
| Apply realm changes, add missing users | `make realm` |
| Drift check (exit 0 = clean) | `make realm-plan` |
| Admin console | https://localhost:8443/admin (bootstrap admin in `~/.sentinelcloud/keycloak/bootstrap-admin.env`) |
| Unlock a user | admin console → Users → user → *Brute force: unlock*, or the admin API (see `tests/m5/iam.sh`) |
