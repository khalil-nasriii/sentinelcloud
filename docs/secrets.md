# Secrets management with Vault (M5)

Vault 2.2.2 (official `hashicorp/vault` chart 0.35.0) in the `security` namespace: one server, integrated
**Raft** storage on a 1 GiB PVC, **TLS** on the listener (certificate from the lab CA via cert-manager),
UI at **https://vault.localhost:8443** (TLS passthrough: Traefik never decrypts Vault traffic). Not dev mode.
Configuration is code: `infrastructure/opentofu/50-vault` (`make vault-config`).

## What lives where
| Secret | Where | Who can read it |
|---|---|---|
| Unseal key shares (5, threshold 3) | `~/.sentinelcloud/vault/init.json` (0600) | the operator. Lab shortcut: in a team, 5 people, PGP-encrypted |
| Initial root token | **revoked** after the first configuration | nobody |
| platform-admin token (periodic 168 h) | `~/.sentinelcloud/vault/admin-token` (0600) | the operator |
| PostgreSQL "vault" role password (per HR database) | **only inside Vault** (rotated by `database/rotate-root` right after setup) | nobody else |
| HR app database login | generated per pod by Vault, rendered to `/vault/secrets/db` (in-memory volume, mode 0400) | that pod only |
| HR app configuration | KV v2 `kv/hr-api/<env>/config` | that environment's app |
| Keycloak bootstrap admin | `~/.sentinelcloud/keycloak/bootstrap-admin.env` (0600) + Secret `identity/keycloak-bootstrap-admin` | operator, platform admins |

Nothing above is in Git. `.gitignore` covers key and init files and gitleaks scans every commit.

## How the HR API gets its database password
```mermaid
sequenceDiagram
    autonumber
    participant K as kubelet
    participant I as vault-agent-init (in the hr-api pod)
    participant V as Vault (security ns)
    participant P as PostgreSQL hr-db
    participant A as api container
    K->>I: projected ServiceAccount token, audience "vault", 10 min
    I->>V: login auth/kubernetes role hr-api-<env> (TokenReview checks SA, namespace, audience)
    V-->>I: Vault token, policy hr-api-<env>
    I->>V: read database/creds/hr-api-<env>
    V->>P: CREATE ROLE "v-kubernet-hr-api-..." LOGIN VALID UNTIL ... IN ROLE app
    V-->>I: username, password, lease (prod 1 h, max 24 h)
    I->>A: /vault/secrets/db (then the sidecar renews the lease and rewrites the file)
    A->>P: each NEW connection reads the file; pooled connections recycle every 60 s
```
- The api container has no Kubernetes API token and cannot log in to Vault itself. The sidecar's token has
  audience `vault`, which the Kubernetes API rejects, so it cannot be used against the cluster either.
- Each login is a separate PostgreSQL role that acts as `app` (`ALTER ROLE … SET role = 'app'`), so tables
  created by migrations stay owned by `app`.
- Revocation terminates the role's sessions and drops the role, so a revoked credential is dead at once.
- TTLs: production 1 h (max 24 h); development 2 min (max 10 min), deliberately short so rotation is visible.

## Policies (least privilege)
| Policy | Can | Cannot |
|---|---|---|
| `hr-api-production` | read `database/creds/hr-api-production`, `kv/data/hr-api/production/*` | anything in development, any other path |
| `hr-api-development` | the same for development | anything in production |
| `platform-admin` | manage auth, mounts, policies, audit, leases, database and KV config | seal, unseal, rekey, generate root, raw storage, Raft snapshot restore |
Kubernetes auth roles are bound to ServiceAccount `hr-api` **and** its namespace **and** audience `vault`.

## Audit
A file audit device writes every request and response as JSON to the pod's stdout (`kubectl logs vault-0`), with
secret values HMAC-ed. Loki collects it in M8. If an audit device cannot write, Vault refuses the request.

## Unseal procedure (after every Vault pod restart)
1. `kubectl -n security get pod vault-0`: Running but 0/1 Ready means sealed.
2. `make vault-unseal`: 3 shares, sent over stdin into the pod (never on a command line).
3. `make vault-config` renews the admin token and checks for drift.

While sealed, the app keeps its current database login (PostgreSQL does not need Vault), but no new pod can start
and no lease can be renewed. Development credentials expire after at most 2 minutes without renewal.

### Root token, when it is truly needed
`vault operator generate-root -init`, then 3 key holders each run `vault operator generate-root` with their
share. Decode the result with the OTP from the init step, do the task, and `vault token revoke` it immediately.

## First-time setup order
`make keycloak-image identity` → `make vault-init` → `make vault-unseal` → `make vault-db-bootstrap` →
`make vault-config` (revokes root) → `make realm` → deploy the app (`make deploy-dev deploy-prod`).
`make lab` runs the whole sequence in the right order (`scripts/rebuild.sh`): the app chart creates the HR databases,
Vault's database setup needs them, and the app pods wait in `vault-agent-init` until Vault is configured.

## Threat model notes
| Threat | Control |
|---|---|
| Database password stolen from Git, etcd, a backup of Secrets or `kubectl get secret` | it is not in any of them; each pod has its own short-lived login |
| A credential leaks anyway | expires (1 h prod / 2 min dev) or is revoked with one call (`sys/leases/revoke-prefix`) |
| A compromised dev pod reads production credentials | policy and auth role are per namespace; tested (403) |
| A developer mounts a Secret into a pod to read it | RBAC `sentinel-developer` (no get secrets, no exec) + Kyverno `restrict-secret-references` |
| Vault traffic sniffed | TLS from client to Vault (passthrough at Traefik); NetworkPolicy lets only hr-api and Traefik reach 8200 |
| Stolen unseal shares | lab shortcut (one file). Mitigation in a team: split shares, PGP at init, auto-unseal with an HSM/KMS |
| Insider with the platform-admin token | cannot generate root or read raw storage; every request is in the audit log |
