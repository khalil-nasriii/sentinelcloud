#!/usr/bin/env bash
# One-time Vault initialisation: 5 unseal key shares, any 3 unseal (Shamir).
# Output goes ONLY to ~/.sentinelcloud/vault/init.json (0600). In a real team the 5 shares would go to 5
# different people (PGP-encrypted with -pgp-keys) and the file would never exist in one place.
set -euo pipefail
dir="$HOME/.sentinelcloud/vault"
umask 077
mkdir -p "$dir" && chmod 700 "$dir"
for _ in $(seq 60); do kubectl -n security get pod vault-0 >/dev/null 2>&1 && break; sleep 5; done   # created a moment after 'make identity'
kubectl -n security wait pod/vault-0 --for=jsonpath='{.status.phase}'=Running --timeout=300s >/dev/null
if kubectl -n security exec vault-0 -- vault status -format=json 2>/dev/null | jq -e '.initialized' >/dev/null; then
  echo "Vault is already initialised; nothing to do."
  exit 0
fi
[ -e "$dir/init.json" ] && { echo "refusing to overwrite $dir/init.json"; exit 1; }
kubectl -n security exec vault-0 -- vault operator init -key-shares=5 -key-threshold=3 -format=json > "$dir/init.json"
chmod 600 "$dir/init.json"
echo "initialised; keys and initial root token in $dir/init.json (0600)"
