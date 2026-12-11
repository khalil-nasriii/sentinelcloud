#!/usr/bin/env bash
# The whole lab, from no cluster to every app running, using only this repository and make targets.
# Times every stage. Needs the toolchain (make bootstrap) and Docker. Run after 'make destroy'.
set -euo pipefail
cd "$(dirname "$0")/.."
T0=$(date +%s)
LOGS=${TMPDIR:-/tmp}
stage() {
  local name=$1 s
  shift
  s=$(date +%s)
  echo "### $name: $*"
  "$@"
  printf 'TIMING %-26s %5ds\n' "$name" $(( $(date +%s) - s ))
}

apps_and_vault() {
  # The app chart creates the HR databases; Vault needs those databases for its own setup, and the app
  # pods need Vault to start. So: deploy (pods wait in vault-agent-init), set Vault up, pods complete.
  make deploy-dev > "$LOGS/rebuild-deploy-dev.log" 2>&1 &
  local d=$!
  make deploy-prod > "$LOGS/rebuild-deploy-prod.log" 2>&1 &
  local p=$!
  for ns in development production; do
    for _ in $(seq 60); do kubectl -n "$ns" get cluster.postgresql.cnpg.io hr-db >/dev/null 2>&1 && break; sleep 5; done
    kubectl -n "$ns" wait cluster.postgresql.cnpg.io/hr-db --for=condition=Ready --timeout=600s
  done
  make vault-db-bootstrap
  make vault-config
  wait "$d" || { tail -20 "$LOGS/rebuild-deploy-dev.log"; return 1; }
  wait "$p" || { tail -20 "$LOGS/rebuild-deploy-prod.log"; return 1; }
  tail -n 2 "$LOGS/rebuild-deploy-dev.log" "$LOGS/rebuild-deploy-prod.log"
}

stage cluster+baseline+platform make up
stage lab-ca+apiserver-oidc     make ca
stage kyverno-policies          make policies
stage kubelogin                 make kubelogin
stage images                    make push keycloak-image vault-agent-image
stage keycloak+vault            make identity
stage realm+users               make realm
stage vault-init+unseal         bash -c 'make vault-init && make vault-unseal'
stage apps+vault-config         apps_and_vault
stage seed-production           make seed ENV=prod
stage personas                  make personas
# M8-M9 (added 2026-12-11; M5's rebuild stopped at the apps). Argo CD adopts the HR releases deployed above.
stage observability             make observability
stage gitops                    make gitops
stage runtime-security          make runtime-security
printf 'TIMING %-26s %5ds\n' TOTAL $(( $(date +%s) - T0 ))
