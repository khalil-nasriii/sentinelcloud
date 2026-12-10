#!/usr/bin/env bash
# Applies OpenTofu stage 40 (realm "sentinel") and provisions the synthetic users, through a port-forward
# to the Keycloak service. Admin credentials come from ~/.sentinelcloud/keycloak/bootstrap-admin.env.
# Usage: scripts/keycloak-realm.sh [apply|plan]
set -euo pipefail
cd "$(dirname "$0")/.."
action=${1:-apply}
set -a; . "$HOME/.sentinelcloud/keycloak/bootstrap-admin.env"; set +a
export KEYCLOAK_URL=http://127.0.0.1:18080
kubectl -n identity port-forward svc/keycloak 18080:8080 >/dev/null 2>&1 &
pf=$!; trap 'kill $pf 2>/dev/null' EXIT
for _ in $(seq 30); do curl -sf "$KEYCLOAK_URL/realms/master" >/dev/null && break; sleep 1; done
tofu -chdir=infrastructure/opentofu/40-realm init -input=false >/dev/null
if [ "$action" = plan ]; then
  tofu -chdir=infrastructure/opentofu/40-realm plan -input=false -no-color -detailed-exitcode
else
  tofu -chdir=infrastructure/opentofu/40-realm apply -input=false -auto-approve -no-color
  python3 scripts/keycloak-users.py
fi
