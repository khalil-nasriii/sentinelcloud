#!/usr/bin/env bash
# Trivy security gate for a container image. The same script runs in CI and on the workstation.
#
#   scripts/trivy-gate.sh <image-ref> [<output-dir>]
#
# 1. Report: every vulnerability, all severities, fixed or not (informational, never fails).
# 2. Gate:   FAILS (exit 1) on any HIGH or CRITICAL vulnerability that has a fix available,
#            or on any secret baked into the image. Unfixed CVEs are reported but do not block:
#            nobody can act on them yet, and blocking on them would teach people to bypass the gate.
#            Accepted risks go in security/trivy/trivyignore.yaml, each with a reason and an expiry date.
# 3. SBOM:   CycloneDX JSON of the image (written only when an output dir is given).
set -euo pipefail

image=${1:?usage: trivy-gate.sh <image-ref> [<output-dir>]}
out=${2:-}
root="$(cd "$(dirname "$0")/.." && pwd)"
ignore="$root/security/trivy/trivyignore.yaml"
common=(--quiet --ignorefile "$ignore" --pkg-types os,library)

tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
report="${out:-$tmp}/trivy-report.json"; mkdir -p "$(dirname "$report")"

echo "== Trivy $(trivy --version | awk '/^Version/{print $2}') report: $image (all severities, informational)"
trivy image "${common[@]}" --scanners vuln --format json --exit-code 0 -o "$report" "$image"
jq -r '
  [.Results[]? | .Target as $t | .Class as $c | .Vulnerabilities[]? | {t: $t, c: $c, s: .Severity, fix: ((.FixedVersion // "") != "")}]
  | group_by(.t) | .[] | . as $v
  | "  \($v[0].t) [\($v[0].c)]: \($v | length) total; " +
    (["CRITICAL","HIGH","MEDIUM","LOW","UNKNOWN"]
     | map(. as $s | "\($s) \([$v[] | select(.s == $s)] | length) (fixable \([$v[] | select(.s == $s and .fix)] | length))")
     | join(", "))' "$report"
[ "$(jq '[.Results[]?.Vulnerabilities[]?] | length' "$report")" = 0 ] && echo "  no vulnerabilities found"

if [ -n "$out" ]; then
  trivy image --quiet --format cyclonedx -o "$out/sbom.cdx.json" "$image"
  echo "== SBOM: $out/sbom.cdx.json ($(jq '.components | length' "$out/sbom.cdx.json") components); full report: $report"
fi

echo "== GATE: fixable HIGH/CRITICAL vulnerabilities and embedded secrets"
set +e
trivy image "${common[@]}" --scanners vuln,secret --severity HIGH,CRITICAL --ignore-unfixed \
  --format table --exit-code 1 "$image"
rc=$?
set -e
if [ $rc -eq 0 ]; then echo "GATE PASSED: $image"; else echo "GATE FAILED: $image (exit $rc)"; fi
exit $rc
