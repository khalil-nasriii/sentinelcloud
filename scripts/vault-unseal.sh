#!/usr/bin/env bash
# Unseal Vault with 3 of the 5 key shares. Needed after every Vault pod restart (manual unseal, ADR 0004).
# Keys travel over stdin into the pod, never on a command line.
set -euo pipefail
init="$HOME/.sentinelcloud/vault/init.json"
[ -r "$init" ] || { echo "missing $init"; exit 1; }
kubectl -n security wait pod/vault-0 --for=jsonpath='{.status.phase}'=Running --timeout=300s >/dev/null
for i in 0 1 2; do
  jq -r ".unseal_keys_b64[$i]" "$init" \
    | kubectl -n security exec -i vault-0 -- sh -c 'read -r k; printf "{\"key\":\"%s\"}" "$k" > /tmp/.k; vault write -format=json sys/unseal @/tmp/.k >/dev/null; rc=$?; rm -f /tmp/.k; exit $rc' \
    || true
done
kubectl -n security exec vault-0 -- vault status | grep -E '^(Initialized|Sealed|Unseal Progress|Storage Type)'
