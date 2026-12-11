#!/usr/bin/env bash
# Creates Grafana's local admin credential outside the repository (break-glass account; people log in with
# their own accounts once Grafana is wired to Keycloak).
#   ~/.sentinelcloud/grafana/admin.env (0600)  ->  Secret monitoring/grafana-admin
# Idempotent: an existing credential is reused. The password never appears in argv, Git or OpenTofu state.
set -euo pipefail
dir="$HOME/.sentinelcloud/grafana"
umask 077
mkdir -p "$dir" && chmod 700 "$dir"
env_file="$dir/admin.env"
if [ ! -f "$env_file" ]; then
  printf 'GRAFANA_USER=sentinel-admin\nGRAFANA_PASSWORD=%s\n' "$(openssl rand -base64 48 | tr -dc 'A-Za-z0-9' | cut -c1-32)" > "$env_file"
  echo "created $env_file"
fi
# shellcheck disable=SC1090
. "$env_file"
kubectl -n monitoring create secret generic grafana-admin \
  --from-file=admin-user=<(printf %s "$GRAFANA_USER") --from-file=admin-password=<(printf %s "$GRAFANA_PASSWORD") \
  --dry-run=client -o yaml | kubectl apply -f - >/dev/null
echo "secret monitoring/grafana-admin in sync with $env_file"
