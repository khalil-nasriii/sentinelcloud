# ADR 0004: Keycloak deployment, secret delivery and Vault unseal

- Status: accepted (2026-12-10)
- Evidence: `tests/m5/`

## 1. Keycloak: plain manifests (small Helm chart) with an optimized image, not the Keycloak Operator

| Option | For | Against |
|---|---|---|
| Keycloak Operator | Official; manages realm imports and upgrades | Another controller (~250 MB) and two CRDs for one instance; the realm import CRD is all-or-nothing and cannot show a plan/diff |
| Bitnami chart | Popular | Excluded by the brief (Bitnami images moved behind a paywall in 2025; not the official image) |
| **Own chart, official image** | ~120 lines we fully understand; same pattern as the HR app (CNPG database, NetworkPolicy, Ingress); no extra controller RAM | Upgrades are our job (change the base digest, rebuild) |

The image is built `FROM quay.io/keycloak/keycloak:26.8.2@sha256:…` with `kc.sh build` (PostgreSQL, health,
metrics baked in). An optimized image starts in ~5 s, and because it never rebuilds at start-up it can run with
`readOnlyRootFilesystem`. Production mode (`start --optimized`), never `start-dev`.

The **realm is code** in OpenTofu (`keycloak/keycloak` provider, stage 40). `tofu plan` gives a reviewable diff
and drift detection (`make realm-plan`), which neither realm JSON import nor the operator's import CRD gives.
Users are provisioned by a script (data, like an HR feed), not by OpenTofu.

## 2. Secret delivery: Vault Agent Injector (not ESO, not VSO)

| Option | Where the secret ends up | For | Against |
|---|---|---|---|
| External Secrets Operator | a Kubernetes Secret | Simple for apps that read env vars | The value lands in etcd and in every tool that can read Secrets; dynamic credentials need a refresh loop and a pod restart |
| Vault Secrets Operator | a Kubernetes Secret | Official, supports dynamic secrets and rollout restarts | Same: the credential is copied into a Secret |
| **Vault Agent Injector** | a file in an in-memory volume of the pod | The credential never exists as a Kubernetes object; the agent renews the lease and rewrites the file; per-pod identity | A sidecar per pod (~20 MB); the app must re-read the file (done: new connections read it) |

The point of M5 was to get the database password *out of* Kubernetes Secrets. ESO and VSO would put it back.
The injector's webhook is restricted to the `production` and `development` namespaces. Its failure policy is
`Ignore`: if the injector is down, pods start without credentials and fail readiness (visible), instead of
blocking every pod creation in those namespaces.

## 3. Unseal: manual Shamir 3-of-5 (not auto-unseal)

| Option | For | Against |
|---|---|---|
| **Manual (Shamir, 5 shares, threshold 3)** | No dependency on a cloud KMS; it is the real procedure and the one interviewers ask about | A restarted Vault stays sealed until 3 key holders act; the app keeps its current DB login meanwhile, but no new credentials are issued |
| Auto-unseal (cloud KMS / HSM) | Restarts are unattended | Needs a KMS. Without a cloud account the only option is "transit" unseal from *another* Vault, which just moves the problem |
| Dev mode | Zero effort | In-memory, unsealed, root token "root": never acceptable |

In the lab the 5 shares sit in one file (`~/.sentinelcloud/vault/init.json`, 0600). That is a stated lab shortcut:
in a team the shares go to 5 people, PGP-encrypted at init (`-pgp-keys`). The initial root token is revoked after
configuration. Day-to-day changes use a `platform-admin` token that cannot seal, rekey or generate a root token.

## Consequences
- After a Vault pod restart: `make vault-unseal`. Development credentials (TTL 2 min, max 10 min) stop renewing
  while sealed; production (1 h / 24 h) rides through an outage of up to an hour.
- Keycloak's admin bootstrap user is "temporary" by Keycloak's definition (a banner says so); OpenTofu and the
  user script use it. Replacing it with a dedicated service-account client is listed as remaining work.

## 4. kubectl login: structured AuthenticationConfiguration, issuer `https://localhost:8443` (M5 rebuild)

| Option | For | Against |
|---|---|---|
| `--oidc-*` API server flags | Classic, widely documented | One issuer, no CEL rules, needs a restart for any change; deprecated in favour of the structured file |
| **Structured `AuthenticationConfiguration`** (GA 1.34) | Separate issuer and discovery URL; CEL claim and user rules (`azp == kubernetes`, no `system:` names); reloaded without a restart | Newer, fewer examples |
| An auth proxy in front of the API (e.g. Pinniped, kube-oidc-proxy) | Works without API server flags | One more component, and the cluster had to be rebuilt anyway |

The issuer had to change from `auth.localhost` to `localhost`: `*.localhost` subdomains resolve only in browsers,
not in WSL or in Go programs (kubectl, kubelogin), and fixing that would mean a hosts-file change on the machine.
Inside the server node the API server cannot use `localhost:8443` either, so it fetches keys through a host alias
(`auth.sentinel.internal`) to a fixed ClusterIP in front of Traefik. Enabling all of this required recreating the
cluster (k3d applies API server arguments and mounts only at creation): approved by the owner, and used as a
full reproducibility test (`tests/m5-rebuild/`).
