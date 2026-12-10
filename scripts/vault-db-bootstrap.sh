#!/usr/bin/env bash
# Creates the "vault" PostgreSQL role in each HR database: it may create short-lived roles that are
# members of "app" (ADMIN OPTION) and terminate their sessions (pg_signal_backend). Not a superuser.
# Prints nothing secret. The bootstrap password lives in ~/.sentinelcloud/vault/db-bootstrap.json (0600)
# only until Vault rotates it (make vault-config deletes the file afterwards).
set -euo pipefail
dir="$HOME/.sentinelcloud/vault"; umask 077; mkdir -p "$dir"
out="$dir/db-bootstrap.json"
echo '{}' > "$out"
for ns in production development; do
  pw=$(openssl rand -base64 48 | tr -dc 'A-Za-z0-9' | cut -c1-40)
  pod=$(kubectl -n "$ns" get pod -l cnpg.io/cluster=hr-db,cnpg.io/instanceRole=primary -o jsonpath='{.items[0].metadata.name}')
  # SQL (with the password) goes over stdin to the local superuser socket, never on a command line.
  kubectl -n "$ns" exec -i "$pod" -c postgres -- psql -q -v ON_ERROR_STOP=1 -d app >/dev/null <<SQL
DO \$\$ BEGIN
  IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'vault') THEN CREATE ROLE vault; END IF;
END \$\$;
ALTER ROLE vault WITH LOGIN CREATEROLE NOSUPERUSER PASSWORD '$pw';
GRANT app TO vault WITH ADMIN OPTION;
GRANT pg_signal_backend TO vault;
SQL
  jq --arg ns "$ns" --arg pw "$pw" '.[$ns] = $pw' "$out" > "$out.tmp" && mv "$out.tmp" "$out"
  echo "$ns: role vault ready on $pod"
done
chmod 600 "$out"
