#!/usr/bin/env bash
# Prints the HR API image reference to use for test pods: the one production runs (since 2026-12-11 the
# CI-signed GHCR image pinned by digest, so test pods pass verify-image-signatures-production too).
#   IMG=$(tests/lib/hr-image.sh)          or   tests/lib/hr-image.sh values prod   (what Git says instead)
set -euo pipefail
cd "$(dirname "$0")/../.."
if [ "${1:-}" = values ]; then
  v=applications/hr-api/chart/values-${2:-prod}.yaml
  repo=$(yq '.image.repository // "sentinel-registry:5000/hr-api"' "$v"); tag=$(yq '.image.tag' "$v"); d=$(yq '.image.digest // ""' "$v")
  echo "$repo:$tag${d:+@$d}"
else
  kubectl -n production get deploy hr-api -o jsonpath='{.spec.template.spec.containers[?(@.name=="api")].image}'
fi
