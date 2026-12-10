#!/usr/bin/env bash
# M5 identity tests, live, with real Keycloak tokens through the TLS ingress.
#   1. MFA matrix: who can log in with password only, who needs a TOTP code
#   2. token properties: issuer, audience, lifetime, roles
#   3. role matrix against the HR API in production and development (scenario 1 included)
#   4. tokens the API must refuse (other realm, tampered, missing)
#   5. brute-force protection (on a throwaway login attempt, then reset by the admin API)
set -u
cd "$(dirname "$0")/../.."
. tests/m5/lib.sh
pass=0; fail=0
check() { if [ "$2" = "$3" ]; then printf 'PASS  %-62s %s\n' "$1" "$3"; pass=$((pass+1)); else printf 'FAIL  %-62s expected %s, got %s\n' "$1" "$2" "$3"; fail=$((fail+1)); fi; }
grant() { token_response "$@" | jq -r 'if .access_token then "token" else .error + ": " + .error_description end'; }
wrong_code() { printf '%06d' $(( (10#$(totp "$1") + 1) % 1000000 )); }

echo "== discovery (what the API trusts)"
"${CURL[@]}" "$KC/realms/sentinel/.well-known/openid-configuration" | jq -c '{issuer, jwks_uri, id_token_signing_alg_values_supported}'

echo; echo "== 1. MFA matrix (password grant on the lab test client; the browser flow uses the same condition)"
for u in alice.employee carol.employee dana.dev; do
  check "$u: password only -> token (no MFA role)" token "$(grant "$u" none)"
done
for u in bob.manager dave.manager hr.admin sam.analyst pat.admin; do
  check "$u: password only -> refused" "invalid_grant: Invalid user credentials" "$(grant "$u" none)"
  sleep 2   # two failures less than 1 s apart trip Keycloak's quick-login lockout (60 s); see section 5
  check "$u: password + wrong TOTP -> refused" "invalid_grant: Invalid user credentials" "$(grant "$u" "$(wrong_code "$u")")"
  sleep 2
  t=$(token "$u")
  check "$u: password + TOTP -> token" yes "$([ -n "$t" ] && echo yes || echo no)"
done
alice_pw_wrong=$(printf 'grant_type=password&client_id=hr-test-cli&username=alice.employee&password=WrongPassword1!' \
  | "${CURL[@]}" -X POST "$TOKEN_URL" -d @- | jq -r .error)
check "alice.employee: wrong password -> refused" invalid_grant "$alice_pw_wrong"
token_response alice.employee none >/dev/null   # a success resets alice's failure counter

echo; echo "== 2. token properties"
A=$(token alice.employee); H=$(token hr.admin); B=$(token bob.manager); S=$(token sam.analyst)
check "issuer"                                   "https://auth.localhost:8443/realms/sentinel" "$(printf %s "$A" | claims -r .iss)"
check "audience contains hr-api"                 true "$(printf %s "$A" | claims '(.aud | if type=="array" then . else [.] end) | index("hr-api") != null')"
check "access token lifetime (s)"                300 "$(printf %s "$A" | claims '.exp - .iat')"
check "signing algorithm"                        RS256 "$(printf %s "$A" | jwt_part 1 | jq -r .alg)"
check "hr.admin roles include hr-admin"          true "$(printf %s "$H" | claims '.realm_access.roles | index("hr-admin") != null')"
check "sam.analyst has no HR role"               false "$(printf %s "$S" | claims '.realm_access.roles | any(. == "employee" or . == "manager" or . == "hr-admin")')"
echo "   alice:  $(printf %s "$A" | claims -c '{preferred_username, roles: .realm_access.roles, azp}')"
echo "   hr:     $(printf %s "$H" | claims -c '{preferred_username, roles: .realm_access.roles, azp}')"

echo; echo "== 3. role matrix through the ingress (Scenario 1: employee 403, hr-admin with MFA 200)"
for env in production:hr.localhost development:hr-dev.localhost; do
  ns=${env%%:*}; host=${env#*:}; base="https://$host:8443/api/v1"
  code() { "${CURL[@]}" -o /dev/null -w '%{http_code}' "$@"; }
  echo "-- $ns ($host)"
  check "$ns employee  GET /admin/audit-log"   403 "$(code -H "Authorization: Bearer $A" "$base/admin/audit-log")"
  check "$ns hr-admin  GET /admin/audit-log"   200 "$(code -H "Authorization: Bearer $H" "$base/admin/audit-log")"
  check "$ns manager   GET /admin/audit-log"   403 "$(code -H "Authorization: Bearer $B" "$base/admin/audit-log")"
  check "$ns employee  GET /me"                200 "$(code -H "Authorization: Bearer $A" "$base/me")"
  check "$ns employee  GET /employees"         403 "$(code -H "Authorization: Bearer $A" "$base/employees")"
  check "$ns manager   GET /employees"         200 "$(code -H "Authorization: Bearer $B" "$base/employees")"
  check "$ns hr-admin  GET /employees"         200 "$(code -H "Authorization: Bearer $H" "$base/employees")"
  check "$ns analyst   GET /me (no HR role)"   403 "$(code -H "Authorization: Bearer $S" "$base/me")"
done

echo; echo "== 4. tokens the API refuses"
set -a; . "$HOME/.sentinelcloud/keycloak/bootstrap-admin.env"; set +a
MASTER=$(printf 'grant_type=password&client_id=admin-cli&username=%s&password=%s' "$KEYCLOAK_USER" "$KEYCLOAK_PASSWORD" \
  | "${CURL[@]}" -X POST "$KC/realms/master/protocol/openid-connect/token" -d @- | jq -r .access_token)
unset KEYCLOAK_PASSWORD
TAMPERED="${H%.*}.$(printf %s "${H##*.}" | rev)"
base=https://hr.localhost:8443/api/v1
code() { "${CURL[@]}" -o /dev/null -w '%{http_code}' "$@"; }
check "no token"                                  401 "$(code "$base/me")"
check "valid token from another realm (master admin)" 401 "$(code -H "Authorization: Bearer $MASTER" "$base/me")"
check "hr-admin token with a tampered signature"  401 "$(code -H "Authorization: Bearer $TAMPERED" "$base/admin/audit-log")"
echo "   API audit log (production) for the refusals:"
kubectl -n production logs -l app.kubernetes.io/name=hr-api -c api --since=2m --prefix=false \
  | grep '"outcome": "denied"' | jq -r '[.status, .actor, .reason] | @tsv' 2>/dev/null | sort | uniq -c | tail -6

echo; echo "== 5. brute-force protection (5 failures, spaced 2 s apart -> temporary lockout)"
for _ in 1 2 3 4 5; do printf 'grant_type=password&client_id=hr-test-cli&username=carol.employee&password=Nope-%s1!' "$RANDOM" \
  | "${CURL[@]}" -X POST "$TOKEN_URL" -d @- >/dev/null; sleep 2; done
check "carol.employee: correct password while locked -> refused" "invalid_grant: Invalid user credentials" "$(grant carol.employee none)"
kubectl -n identity port-forward svc/keycloak 18081:8080 >/dev/null 2>&1 & pf=$!
for _ in $(seq 20); do curl -sf http://127.0.0.1:18081/realms/master >/dev/null && break; sleep 1; done
set -a; . "$HOME/.sentinelcloud/keycloak/bootstrap-admin.env"; set +a
ADM=$(printf 'grant_type=password&client_id=admin-cli&username=%s&password=%s' "$KEYCLOAK_USER" "$KEYCLOAK_PASSWORD" \
  | curl -s -X POST http://127.0.0.1:18081/realms/master/protocol/openid-connect/token -d @- | jq -r .access_token)
unset KEYCLOAK_PASSWORD
CID=$(curl -s -H "Authorization: Bearer $ADM" "http://127.0.0.1:18081/admin/realms/sentinel/users?username=carol.employee&exact=true" | jq -r '.[0].id')
echo "   attack-detection status: $(curl -s -H "Authorization: Bearer $ADM" "http://127.0.0.1:18081/admin/realms/sentinel/attack-detection/brute-force/users/$CID" | jq -c '{disabled, numFailures}')"
curl -s -X DELETE -H "Authorization: Bearer $ADM" "http://127.0.0.1:18081/admin/realms/sentinel/attack-detection/brute-force/users/$CID"
kill $pf 2>/dev/null
check "carol.employee: after admin unlock -> token" token "$(grant carol.employee none)"

echo; echo "SUMMARY: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
