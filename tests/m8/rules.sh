#!/usr/bin/env bash
# Offline checks of the SentinelCloud alert rules with promtool, from the same Prometheus version that runs
# in the cluster (kube-prometheus-stack 96.2.1 -> Prometheus v3.17.0). No cluster needed; CI-friendly.
set -euo pipefail
cd "$(dirname "$0")/../.."
img=quay.io/prometheus/prometheus:v3.17.0
run() { docker run --rm --user "$(id -u):$(id -g)" -v "$PWD":/w -w /w --entrypoint /bin/promtool "$img" "$@"; }
echo "== promtool check rules"; run check rules monitoring/prometheus/rules/sentinel.yaml
echo "== promtool test rules";  run test rules tests/m8/rules-test.yaml
