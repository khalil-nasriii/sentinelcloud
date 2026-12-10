#!/usr/bin/env bash
# Applies OpenTofu stage 50 (Vault configuration) through a port-forward, then finishes the bootstrap:
#   1. rotate the "vault" PostgreSQL passwords so only Vault knows them, and delete the bootstrap file
#   2. on the first run: create the platform-admin token and REVOKE the initial root token
# A new root token, when truly needed, is generated with the unseal key quorum (docs/secrets.md).
set -euo pipefail
cd "$(dirname "$0")/.."
dir="$HOME/.sentinelcloud/vault"; umask 077
export VAULT_ADDR=https://127.0.0.1:8200
CA="$HOME/.sentinelcloud/sentinel-root-ca.crt"

kubectl -n security port-forward svc/vault 8200:8200 >/dev/null 2>&1 &
pf=$!; trap 'kill $pf 2>/dev/null' EXIT
for _ in $(seq 30); do curl -s --cacert "$CA" "$VAULT_ADDR/v1/sys/health" >/dev/null && break; sleep 1; done

if [ -s "$dir/admin-token" ]; then VAULT_TOKEN=$(cat "$dir/admin-token"); else VAULT_TOKEN=$(jq -r .root_token "$dir/init.json"); fi
export VAULT_TOKEN
api() { curl -sf --cacert "$CA" -H "X-Vault-Token: $VAULT_TOKEN" "$@"; }

if [ -s "$dir/db-bootstrap.json" ]; then TF_VAR_db_bootstrap_passwords=$(cat "$dir/db-bootstrap.json"); export TF_VAR_db_bootstrap_passwords; fi
tofu -chdir=infrastructure/opentofu/50-vault init -input=false >/dev/null
tofu -chdir=infrastructure/opentofu/50-vault apply -input=false -auto-approve -no-color

if [ -s "$dir/db-bootstrap.json" ]; then
  for env in production development; do
    api -X POST "$VAULT_ADDR/v1/database/rotate-root/hr-$env" >/dev/null && echo "rotated root credential of connection hr-$env"
  done
  rm -f "$dir/db-bootstrap.json"; echo "deleted the bootstrap password file"
fi

if [ ! -s "$dir/admin-token" ]; then
  api -X POST "$VAULT_ADDR/v1/auth/token/create-orphan" \
    -d '{"policies":["platform-admin"],"period":"168h","display_name":"platform-admin","no_default_policy":false}' \
    | jq -r .auth.client_token > "$dir/admin-token"
  chmod 600 "$dir/admin-token"
  echo "platform-admin token written to $dir/admin-token (periodic 168h, renew with 'make vault-config')"
  api -X POST "$VAULT_ADDR/v1/auth/token/revoke-self" >/dev/null && echo "initial root token revoked"
  jq 'del(.root_token) + {root_token_revoked: true}' "$dir/init.json" > "$dir/init.json.tmp" && mv "$dir/init.json.tmp" "$dir/init.json"
else
  api -X POST "$VAULT_ADDR/v1/auth/token/renew-self" >/dev/null && echo "platform-admin token renewed"
fi
