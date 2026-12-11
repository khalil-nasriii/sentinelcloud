#!/usr/bin/env bash
# Called by 'make destroy' after the cluster is gone. OpenTofu stages 30-50 and the Keycloak/Vault files in
# ~/.sentinelcloud describe objects that died with the cluster (Keycloak users, Vault unseal keys, the
# API server's OIDC file with the old CA). They are MOVED into dated archive folders, never deleted:
#   .state/archive-<time>/   and   ~/.sentinelcloud/archive-<time>/   (both mode 700)
# Delete those folders yourself once you are sure nothing in them is needed.
set -euo pipefail
cd "$(dirname "$0")/.."
ts=$(date +%Y%m%d-%H%M%S)
state_archive=".state/archive-$ts"
home_archive="$HOME/.sentinelcloud/archive-$ts"
mkdir -p "$state_archive" "$home_archive"
chmod 700 "$state_archive" "$home_archive"
shopt -s nullglob
# 60-80 (M8-M9): their state only describes objects inside the deleted cluster too.
for f in .state/30-* .state/40-* .state/50-* .state/60-* .state/70-* .state/80-*; do mv "$f" "$state_archive/"; done
for d in vault keycloak apiserver; do
  if [ -e "$HOME/.sentinelcloud/$d" ]; then mv "$HOME/.sentinelcloud/$d" "$home_archive/"; fi
done
echo "archived stale identity state to $state_archive and $home_archive"
