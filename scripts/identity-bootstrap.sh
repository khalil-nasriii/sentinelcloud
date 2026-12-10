#!/usr/bin/env bash
# Creates the one credential Keycloak needs before it exists: the temporary bootstrap admin.
#   ~/.sentinelcloud/keycloak/bootstrap-admin.env (0600)  ->  Secret identity/keycloak-bootstrap-admin
# Idempotent: an existing credential is reused. Nothing here is ever written into the repository.
set -euo pipefail
dir="$HOME/.sentinelcloud/keycloak"
umask 077
mkdir -p "$dir" && chmod 700 "$dir"
env_file="$dir/bootstrap-admin.env"
if [ ! -f "$env_file" ]; then
  printf 'KEYCLOAK_USER=sentinel-bootstrap-admin\nKEYCLOAK_PASSWORD=%s\n' "$(openssl rand -base64 48 | tr -dc 'A-Za-z0-9' | cut -c1-32)" > "$env_file"
  echo "created $env_file"
fi
# shellcheck disable=SC1090
. "$env_file"
# Values go through file descriptors, not argv, so they never show up in the process list.
kubectl -n identity create secret generic keycloak-bootstrap-admin \
  --from-file=username=<(printf %s "$KEYCLOAK_USER") --from-file=password=<(printf %s "$KEYCLOAK_PASSWORD") \
  --dry-run=client -o yaml | kubectl apply -f - >/dev/null
echo "secret identity/keycloak-bootstrap-admin in sync with $env_file"
