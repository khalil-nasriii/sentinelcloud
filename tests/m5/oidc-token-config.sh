#!/usr/bin/env bash
# oidc-token-config.sh <keycloak-user> <out-file>: a kubeconfig with a fresh Keycloak ID token (5 min),
# obtained through the real login pages (tests/m5/oidc_login.py). For non-interactive tests only:
# people use ~/.sentinelcloud/personas/<user>.oidc.kubeconfig (kubelogin).
set -euo pipefail
cd "$(dirname "$0")/../.."
user=$1 out=$2
t=$(python3 tests/m5/oidc_login.py token "$user" | jq -r '.id_token // empty')
[ -n "$t" ] || { echo "no token for $user" >&2; exit 1; }
w=$(mktemp -d); trap 'rm -rf "$w"' EXIT
kubectl config view --raw --minify -o jsonpath='{.clusters[0].cluster.certificate-authority-data}' | base64 -d > "$w/ca"
(umask 077
 kubectl config --kubeconfig="$out" set-cluster sentinel --server="$(kubectl config view --minify -o jsonpath='{.clusters[0].cluster.server}')" --certificate-authority="$w/ca" --embed-certs >/dev/null
 kubectl config --kubeconfig="$out" set-credentials "$user" --token="$t" >/dev/null
 kubectl config --kubeconfig="$out" set-context t --cluster=sentinel --user="$user" >/dev/null
 kubectl config --kubeconfig="$out" use-context t >/dev/null)
