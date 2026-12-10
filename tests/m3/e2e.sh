#!/usr/bin/env bash
# M3 end-to-end checks through the real ingress (Traefik + cert-manager TLS), as a user would call the API.
# Usage: tests/m3/e2e.sh   (needs: make ca, make realm, the app deployed to development)
#        HOST=hr.localhost NS=production tests/m3/e2e.sh   for production
# Since M5 the tokens are real Keycloak tokens (roles come from the realm, MFA users use their TOTP seed).
set -u
HOST=${HOST:-hr-dev.localhost}
NS=${NS:-development}
BASE="https://$HOST:8443"
CA="$HOME/.sentinelcloud/sentinel-root-ca.crt"
CURL=(curl -sS --cacert "$CA" --resolve "$HOST:8443:127.0.0.1")  # (lib.sh defines its own CURL for Keycloak)
pass=0; fail=0
. "$(dirname "$0")/../m5/lib.sh"
tok() { token "$1"; }
check() { # name expected actual
  if [ "$2" = "$3" ]; then echo "PASS  $1 (got $3)"; pass=$((pass+1)); else echo "FAIL  $1 (expected $2, got $3)"; fail=$((fail+1)); fi; }
code() { "${CURL[@]}" -o /dev/null -w '%{http_code}' "$@"; }

ALICE=$(tok alice.employee employee)
BOB=$(tok bob.manager "manager employee")
HRA=$(tok hr.admin "hr-admin employee")

echo "== TLS: certificate chain verifies against the lab root CA (no -k)"
"${CURL[@]}" -o /dev/null -w 'tls_verify=%{ssl_verify_result} http=%{http_code}\n' "$BASE/healthz"
echo | openssl s_client -connect 127.0.0.1:8443 -servername $HOST -CAfile "$CA" 2>/dev/null | grep -E 'subject=|issuer=|Verify return code'

echo "== health"
check "GET /healthz"                          200 "$(code "$BASE/healthz")"
check "GET /readyz (DB reachable)"            200 "$(code "$BASE/readyz")"
check "GET /metrics is NOT exposed via ingress" 404 "$(code "$BASE/metrics")"
check "plain HTTP has no route (port 8080)"   404 "$(curl -s -o /dev/null -w '%{http_code}' --resolve "$HOST:8080:127.0.0.1" "http://$HOST:8080/healthz")"

echo "== authentication"
check "no token -> 401"                       401 "$(code "$BASE/api/v1/me")"
check "garbage token -> 401"                  401 "$(code -H 'Authorization: Bearer abc.def.ghi' "$BASE/api/v1/me")"  # gitleaks:allow (deliberately invalid token)

echo "== role matrix: admin-only audit log"
check "employee -> /admin/audit-log 403"      403 "$(code -H "Authorization: Bearer $ALICE" "$BASE/api/v1/admin/audit-log")"
check "manager  -> /admin/audit-log 403"      403 "$(code -H "Authorization: Bearer $BOB" "$BASE/api/v1/admin/audit-log")"
check "hr-admin -> /admin/audit-log 200"      200 "$(code -H "Authorization: Bearer $HRA" "$BASE/api/v1/admin/audit-log")"

echo "== role matrix: employees and salaries"
check "employee -> list employees 403"        403 "$(code -H "Authorization: Bearer $ALICE" "$BASE/api/v1/employees")"
check "manager  -> list employees 200"        200 "$(code -H "Authorization: Bearer $BOB" "$BASE/api/v1/employees")"
check "employee -> own profile 200"           200 "$(code -H "Authorization: Bearer $ALICE" "$BASE/api/v1/me")"
MGR_SAL=$("${CURL[@]}" -H "Authorization: Bearer $BOB" "$BASE/api/v1/employees" | jq '[.[] | has("salary")] | any')
check "manager view contains no salaries"     false "$MGR_SAL"
ALICE_ID=$("${CURL[@]}" -H "Authorization: Bearer $HRA" "$BASE/api/v1/employees" | jq '.[] | select(.username=="alice.employee") | .id')
check "employee -> change salary 403"         403 "$(code -X PUT -H "Authorization: Bearer $ALICE" -H 'content-type: application/json' -d '{"salary":"99999"}' "$BASE/api/v1/employees/$ALICE_ID/salary")"
check "hr-admin -> change salary 200"         200 "$(code -X PUT -H "Authorization: Bearer $HRA" -H 'content-type: application/json' -d '{"salary":"73500"}' "$BASE/api/v1/employees/$ALICE_ID/salary")"

echo "== audit trail recorded the denial and the salary change"
"${CURL[@]}" -H "Authorization: Bearer $HRA" "$BASE/api/v1/admin/audit-log?limit=20" \
  | jq -r '.[] | [.ts[0:19], .actor, .action, .outcome, (.details.status // ""), (.details.new // "")] | @tsv' | head -8
echo "== append-only: UPDATE/DELETE on audit_log are rejected by PostgreSQL"
kubectl -n "$NS" exec hr-db-1 -c postgres -- psql -U postgres -d app -tAc "DELETE FROM audit_log" 2>&1 | grep -E "ERROR|DELETE|UPDATE" | head -1
kubectl -n "$NS" exec hr-db-1 -c postgres -- psql -U postgres -d app -tAc "UPDATE audit_log SET actor='x'" 2>&1 | grep -E "ERROR|DELETE|UPDATE" | head -1

echo "== structured JSON log line for the denial"
kubectl -n "$NS" logs deploy/hr-api -c api --since=2m | grep '"outcome": "denied"' | tail -1

echo "SUMMARY: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
