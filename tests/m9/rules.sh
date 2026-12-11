#!/usr/bin/env bash
# Offline checks of the runtime-security alert rules (M9) with the in-cluster Prometheus version's promtool,
# and of the Falco rules with the pinned Falco image. No cluster needed.
set -euo pipefail
cd "$(dirname "$0")/../.."
img=quay.io/prometheus/prometheus:v3.17.0
run() { docker run --rm --user "$(id -u):$(id -g)" -v "$PWD":/w -w /w --entrypoint /bin/promtool "$img" "$@"; }
echo "== promtool check rules"; run check rules monitoring/prometheus/rules/falco.yaml monitoring/prometheus/rules/api-audit.yaml
echo "== promtool test rules";  run test rules tests/m9/rules-test.yaml tests/m9/rules-test-api-audit.yaml
echo "== falco rules validation (falcosecurity/falco:0.45.2)"
docker run --rm -v "$PWD/security/falco:/r:ro" --entrypoint falco falcosecurity/falco:0.45.2 \
  -V /etc/falco/falco_rules.yaml -V /r/sentinel-rules.yaml 2>&1 | grep -E ': (Ok|Invalid)|rror'
