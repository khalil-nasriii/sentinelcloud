#!/usr/bin/env bash
# Moves Argo CD's generated admin password out of the cluster (break-glass account; people log in with
# their own Keycloak accounts once SSO is enabled, ADR 0007).
#   Secret gitops/argocd-initial-admin-secret  ->  ~/.sentinelcloud/argocd/admin.env (0600), then the
#   Secret is deleted, as the Argo CD documentation recommends. The password never appears in argv, Git
#   or OpenTofu state. Idempotent.
set -euo pipefail
dir="$HOME/.sentinelcloud/argocd"
umask 077
mkdir -p "$dir" && chmod 700 "$dir"
env_file="$dir/admin.env"
if kubectl -n gitops get secret argocd-initial-admin-secret >/dev/null 2>&1; then
  {
    printf 'ARGOCD_USER=admin\nARGOCD_PASSWORD='
    kubectl -n gitops get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d
    printf '\n'
  } > "$env_file.new"
  mv "$env_file.new" "$env_file"
  kubectl -n gitops delete secret argocd-initial-admin-secret >/dev/null
  echo "admin password moved to $env_file; in-cluster initial secret deleted"
elif [ -f "$env_file" ]; then
  echo "admin password already in $env_file"
else
  echo "no initial admin secret and no $env_file: reset it with 'argocd account update-password'" >&2
  exit 1
fi
