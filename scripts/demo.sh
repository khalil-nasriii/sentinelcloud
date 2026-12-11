#!/usr/bin/env bash
# The demonstration scenarios of the brief, runnable one at a time (docs/demo-script.md explains each one).
#   scripts/demo.sh 1          employee denied an administrator-only resource (Keycloak token -> 403, hr-admin -> 200)
#   scripts/demo.sh 2          vulnerable image refused: Trivy gate fails it; Kyverno refuses unapproved images
#   scripts/demo.sh 3          controlled suspicious activity in sec-lab raises Falco alerts (prints START)
#   scripts/demo.sh 4 START    analyst investigation: alerts, Falco events and API audit log since START
# Scenarios 5 (security fix through GitOps) and 6 (rollback) create commits: they are step-by-step in the guide.
# Read-only except scenario 3 (harmless commands inside the isolated lab pod). Passwords are never printed.
set -uo pipefail
cd "$(dirname "$0")/.."
export PATH="$HOME/.local/bin:$PATH"
say() { printf '\n\033[1m%s\033[0m\n' "$*"; }

case "${1:-}" in
1)
  # shellcheck source=../tests/m5/lib.sh
  . tests/m5/lib.sh
  base=https://hr.localhost:8443/api/v1
  say "Scenario 1: production HR API, admin-only audit log (GET /api/v1/admin/audit-log)"
  A=$(token alice.employee); H=$(token hr.admin)
  [ -n "$A" ] && [ -n "$H" ] || { echo "could not log in (is Keycloak up? make status)"; exit 1; }
  echo "alice.employee roles: $(printf %s "$A" | claims -c '[.realm_access.roles[] | select(. == "employee" or . == "manager" or . == "hr-admin")]')"
  echo "hr.admin roles:       $(printf %s "$H" | claims -c '[.realm_access.roles[] | select(. == "employee" or . == "manager" or . == "hr-admin")]')  (logged in with password + TOTP)"
  for who in alice.employee hr.admin; do
    t=$A; [ $who = hr.admin ] && t=$H
    echo "$who -> HTTP $("${CURL[@]}" -o /dev/null -w '%{http_code}' -H "Authorization: Bearer $t" "$base/admin/audit-log")"
  done
  echo "no token      -> HTTP $("${CURL[@]}" -o /dev/null -w '%{http_code}' "$base/admin/audit-log")"
  say "The refusal is in the application audit log (Loki, last 2 minutes):"
  kubectl -n production logs -l app.kubernetes.io/name=hr-api -c api --since=2m 2>/dev/null | grep -F '"outcome": "denied"' | grep -F alice.employee | tail -1 |
    jq -c '{ts, actor, roles, action, resource, outcome, status, reason}' 2>/dev/null || echo "(see Grafana: Security investigation, 'Refused requests by actor and resource')"
  ;;
2)
  say "Scenario 2a: the CI security gate (Trivy) on the deliberately vulnerable demo image"
  make --no-print-directory gate-demo 2>&1 | tail -6
  say "Scenario 2b: admission control (Kyverno), server-side dry run in production, nothing is created"
  echo "A fully hardened pod (passes Pod Security 'restricted' and every other policy); only the image differs:"
  signed=$(tests/lib/hr-image.sh); tag=${signed%@*}; tag=${tag##*:}
  # signed by CI (admitted); same code built locally, unsigned (refused); foreign registry; :latest
  for img in "$signed" "sentinel-registry:5000/hr-api:$tag" docker.io/library/python:3.14-slim "sentinel-registry:5000/hr-api:latest"; do
    out=$(cat <<EOF | kubectl apply --dry-run=server -o name -f - 2>&1
apiVersion: v1
kind: Pod
metadata:
  name: demo-image-check
  namespace: production
  labels: { app.kubernetes.io/name: demo-image-check, app.kubernetes.io/part-of: sentinelcloud-tests }
spec:
  automountServiceAccountToken: false
  securityContext: { runAsNonRoot: true, runAsUser: 10001, seccompProfile: { type: RuntimeDefault } }
  containers:
    - name: c
      image: $img
      command: ["python", "-c", "import time; time.sleep(60)"]
      securityContext: { allowPrivilegeEscalation: false, readOnlyRootFilesystem: true, capabilities: { drop: [ALL] } }
      resources: { requests: { cpu: 10m, memory: 32Mi }, limits: { memory: 64Mi } }
EOF
)
    if grep -q '^pod/' <<<"$out"; then printf '  %-48s ADMITTED\n' "${img:0:60}"; else
      printf '  %-48s REFUSED\n' "${img:0:60}"; tr -s ' \n' ' ' <<<"$out" | cut -c1-300 | sed 's/^/      /'; echo; fi
  done
  ;;
3)
  say "Scenario 3: controlled suspicious activity in sec-lab/lab-target (tests/m9/attack-sim.sh)"
  tests/m9/attack-sim.sh
  echo; echo "Alerts arrive in Alertmanager within ~1 minute. Next: scripts/demo.sh 4 <start= value above>"
  ;;
4)
  START=${2:?usage: scripts/demo.sh 4 <START from scenario 3, e.g. 2026-12-11T19:27:43Z>}
  say "Scenario 4: investigation (the same queries as Grafana 'SentinelCloud / Security investigation')"
  echo "Grafana: https://grafana.localhost:8443 -> Dashboards -> SentinelCloud / Security investigation"
  tests/m9/incident.sh "$START" investigate
  ;;
*)
  sed -n '2,9p' "$0"; exit 1 ;;
esac
