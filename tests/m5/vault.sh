#!/usr/bin/env bash
# M5 Vault tests, live.
#   1. server state, TLS through the passthrough route
#   2. least privilege: an hr-api identity can read only its own paths
#   3. dynamic PostgreSQL credentials: TTL, login works, revoked and expired logins are refused by PostgreSQL
#   4. the app keeps working when its credentials are revoked under it (rotation)
#   5. the audit device recorded the reads (checked before the restart below empties the pod log)
#   6. sealed after a restart until unsealed (manual unseal), app unaffected meanwhile
# Uses the platform-admin token (~/.sentinelcloud/vault/admin-token). Prints no secret values.
set -u
cd "$(dirname "$0")/../.."
. tests/m5/lib.sh
pass=0; fail=0
check() { if [ "$2" = "$3" ]; then printf 'PASS  %-64s %s\n' "$1" "$3"; pass=$((pass+1)); else printf 'FAIL  %-64s expected %s, got %s\n' "$1" "$2" "$3"; fail=$((fail+1)); fi; }
VA=https://127.0.0.1:8200
kubectl -n security port-forward svc/vault 8200:8200 >/dev/null 2>&1 & pf=$!
trap 'kill $pf 2>/dev/null' EXIT
for _ in $(seq 30); do curl -s --cacert "$CA" "$VA/v1/sys/health" >/dev/null && break; sleep 1; done
ADMIN=$(cat "$HOME/.sentinelcloud/vault/admin-token")
v() { curl -s --cacert "$CA" -H "X-Vault-Token: $ADMIN" "$@"; }
pgtry() { # ns user password -> "ok:<current_user>/<role>" or the PostgreSQL error
  printf '%s' "$3" | kubectl -n "$1" exec -i hr-db-1 -c postgres -- sh -c \
    "read -r PGPASSWORD; export PGPASSWORD; psql -h 127.0.0.1 -U '$2' -d app -tA -c \"select 'ok:' || session_user || '/' || current_user\" 2>&1" | head -1 | sed 's/^psql: //'
}

echo "== 1. server"
v "$VA/v1/sys/seal-status" | jq -c '{initialized, sealed, t, n, storage_type, version}'
check "initialised, unsealed, 3-of-5, raft" "true false 3 5 raft" "$(v "$VA/v1/sys/seal-status" | jq -r '"\(.initialized) \(.sealed) \(.t) \(.n) \(.storage_type)"')"
check "UI via https://vault.localhost:8443 (TLS passthrough) -> 200" 200 "$("${CURL[@]}" -o /dev/null -w '%{http_code}' https://vault.localhost:8443/v1/sys/health)"
echo | openssl s_client -connect 127.0.0.1:8443 -servername vault.localhost -CAfile "$CA" 2>/dev/null | grep -E '^(subject|issuer)=|Verify return code' | sed 's/^/   /'
check "not dev mode (no in-memory storage)" raft "$(v "$VA/v1/sys/seal-status" | jq -r .storage_type)"
check "audit device enabled (file -> stdout)" "file stdout" "$(v "$VA/v1/sys/audit" | jq -r '.["stdout/"] | "\(.type) \(.options.file_path)"')"

echo; echo "== 2. least privilege (log in exactly as the dev hr-api pod does: SA token with audience 'vault')"
SAT=$(kubectl -n development create token hr-api --audience vault --duration 10m)
login() { jq -n --arg r "$1" --arg j "$2" '{role:$r, jwt:$j}' | curl -s --cacert "$CA" -X POST "$VA/v1/auth/kubernetes/login" -d @-; }
APP=$(login hr-api-development "$SAT" | jq -r .auth.client_token)
check "dev SA logs in to role hr-api-development" yes "$([ -n "$APP" ] && [ "$APP" != null ] && echo yes || echo no)"
check "dev SA cannot use role hr-api-production" 403 "$(login hr-api-production "$SAT" | jq -r 'if .errors then "403" else "200" end')"
DEFAUD=$(kubectl -n development create token hr-api --duration 10m)
check "dev SA token with the default (API) audience is refused" 403 "$(login hr-api-development "$DEFAUD" | jq -r 'if .errors then "403" else "200" end')"
a() { curl -s -o /dev/null -w '%{http_code}' --cacert "$CA" -H "X-Vault-Token: $APP" "$VA/v1/$1"; }
check "app token: read own config kv/hr-api/development"   200 "$(a kv/data/hr-api/development/config)"
check "app token: read production config"                 403 "$(a kv/data/hr-api/production/config)"
check "app token: production DB credentials"              403 "$(a database/creds/hr-api-production)"
check "app token: list secrets engines (sys/mounts)"      403 "$(a sys/mounts)"
check "app token: read Vault policies"                    403 "$(a sys/policies/acl/hr-api-development)"
curl -s --cacert "$CA" -X POST -H "X-Vault-Token: $APP" "$VA/v1/auth/token/revoke-self" >/dev/null

echo; echo "== 3. dynamic PostgreSQL credentials"
P=$(v "$VA/v1/database/creds/hr-api-production")
check "production lease TTL (s)" 3600 "$(jq -r .lease_duration <<<"$P")"
D=$(v "$VA/v1/database/creds/hr-api-development")
check "development lease TTL (s)" 120 "$(jq -r .lease_duration <<<"$D")"
v "$VA/v1/database/roles/hr-api-production" | jq -c '.data | {default_ttl, max_ttl}' | sed 's/^/   production role: /'
PU=$(jq -r .data.username <<<"$P")
echo "   issued: $PU (password not shown)"
check "production creds log in; session acts as role app" "ok:$PU/app" "$(pgtry production "$PU" "$(jq -r .data.password <<<"$P")")"
v -X PUT "$VA/v1/sys/leases/revoke" -d "{\"lease_id\":\"$(jq -r .lease_id <<<"$P")\"}"
R=$(pgtry production "$PU" "$(jq -r .data.password <<<"$P")")
check "after lease revoke, PostgreSQL refuses the login" refused "$(grep -qiE 'authentication failed|does not exist' <<<"$R" && echo refused || echo "$R")"
echo "   postgres said: $R"
DU=$(jq -r .data.username <<<"$D")
check "development creds log in" "ok:$DU/app" "$(pgtry development "$DU" "$(jq -r .data.password <<<"$D")")"
echo "   waiting for the 120 s development TTL to run out (no renewal)..."
sleep 130
R=$(pgtry development "$DU" "$(jq -r .data.password <<<"$D")")
check "after TTL expiry, PostgreSQL refuses the login" refused "$(grep -qiE 'authentication failed|does not exist' <<<"$R" && echo refused || echo "$R")"
echo "   postgres said: $R"
check "the expired role was dropped from PostgreSQL" 0 "$(kubectl -n development exec hr-db-1 -c postgres -- psql -tA -d app -c "select count(*) from pg_roles where rolname = '$DU'")"
for ns in production development; do
  check "$ns: hr-api pods reference no CNPG Secret (hr-db-app)" 0 \
    "$(kubectl -n $ns get pods -l app.kubernetes.io/name=hr-api -o json | grep -c 'hr-db-app')"
done

echo; echo "== 4. app across a credential rotation (development: revoke every hr-api lease under the running app)"
appuser() { kubectl -n development exec hr-db-1 -c postgres -- psql -tA -d app -c \
  "select string_agg(distinct usename, ',') from pg_stat_activity where usename like 'v-kubernet-hr-api-d%'"; }
ready() { "${CURL[@]}" -o /dev/null -w '%{http_code}' https://hr-dev.localhost:8443/readyz; }
# a fresh token per call (cached while valid): the loop below can outlive one 5-minute access token
api()   { "${CURL[@]}" -o /dev/null -w '%{http_code}' -H "Authorization: Bearer $(token hr.admin)" https://hr-dev.localhost:8443/api/v1/employees; }
BEFORE=$(appuser); echo "   app DB login before: $BEFORE   readyz=$(ready) api=$(api)"
v -X PUT "$VA/v1/sys/leases/revoke-prefix/database/creds/hr-api-development" -o /dev/null -w '   revoke-prefix -> HTTP %{http_code}\n'
t0=$(date +%s); first_bad=""; recovered=""
for _ in $(seq 60); do
  r=$(ready); now=$(( $(date +%s) - t0 ))
  [ "$r" != 200 ] && [ -z "$first_bad" ] && first_bad=$now
  if [ "$r" = 200 ] && [ -n "$(appuser)" ] && [ "$(appuser)" != "$BEFORE" ]; then recovered=$now; break; fi
  sleep 5
done
AFTER=$(appuser)
echo "   first failed readyz at +${first_bad:-never}s, recovered with new login at +${recovered:-never}s"
echo "   app DB login after:  $AFTER"
check "app recovered on new credentials (different login)" yes "$([ -n "$recovered" ] && [ "$AFTER" != "$BEFORE" ] && echo yes || echo no)"
check "API through ingress after rotation" 200 "$(api)"
kubectl -n development logs deploy/hr-api -c vault-agent --since=6m 2>/dev/null | grep -iE 'render|lease|error' | tail -4 | cut -c1-220 | sed 's/^/   agent: /'
kubectl -n development get pod -l app.kubernetes.io/name=hr-api -o jsonpath='   pod restarts: {range .items[*].status.containerStatuses[*]}{.name}={.restartCount} {end}{"\n"}'

echo; echo "== 5. audit device: the reads are recorded (values HMAC-ed, never in clear)"
AUD=$(kubectl -n security logs vault-0 --since=30m 2>/dev/null)
echo "$AUD" | grep '^{' | jq -c 'select(.type=="response" and (.request.path|test("^database/creds/"))) | {time, path: .request.path, who: (.auth.display_name // .auth.metadata.service_account_name), ns: .auth.metadata.service_account_namespace}' 2>/dev/null | tail -4 | sed 's/^/   /'
seen() { echo "$AUD" | grep '^{' | jq -r --arg p "$1" --arg w "$2" 'select(.type=="response" and .request.path==$p and ((.auth.display_name // "")|test($w)))|1' 2>/dev/null | head -1 | grep -q 1 && echo yes || echo no; }
check "audit: the app (dev SA) re-read database/creds after rotation" yes "$(seen database/creds/hr-api-development kubernetes-development-hr-api)"
check "audit: the app identity read its KV config (section 2)"        yes "$(seen kv/data/hr-api/development/config kubernetes-development-hr-api)"
check "audit: the denied production read is recorded too"             yes "$(echo "$AUD" | grep '^{' | jq -r 'select(.type=="response" and .request.path=="database/creds/hr-api-production" and .error != null and ((.auth.display_name // "")|test("development")))|1' 2>/dev/null | head -1 | grep -q 1 && echo yes || echo no)"
check "audit: platform-admin issuing production credentials"          yes "$(seen database/creds/hr-api-production platform-admin)"
check "the issued password is not in the audit log in clear" 0 "$(echo "$AUD" | grep -c -F -e "$(jq -r .data.password <<<"$D")")"

echo; echo "== 6. sealed after restart until unsealed"
kill $pf 2>/dev/null
kubectl -n security delete pod vault-0 --wait=true >/dev/null
kubectl -n security wait pod/vault-0 --for=jsonpath='{.status.phase}'=Running --timeout=180s >/dev/null
kubectl -n security port-forward svc/vault 8200:8200 >/dev/null 2>&1 & pf=$!
for _ in $(seq 30); do curl -s --cacert "$CA" "$VA/v1/sys/health" >/dev/null && break; sleep 1; done
check "after pod restart: sealed" true "$(curl -s --cacert "$CA" "$VA/v1/sys/seal-status" | jq -r .sealed)"
check "while sealed: health endpoint answers 503" 503 "$(curl -s -o /dev/null -w '%{http_code}' --cacert "$CA" "$VA/v1/sys/health")"
check "while sealed: even the admin token gets nothing" 503 "$(v -o /dev/null -w '%{http_code}' "$VA/v1/kv/data/hr-api/production/config")"
check "while sealed: the app still serves (existing DB login)" 200 "$(api)"
scripts/vault-unseal.sh | sed 's/^/   /'
check "after make vault-unseal: sealed" false "$(curl -s --cacert "$CA" "$VA/v1/sys/seal-status" | jq -r .sealed)"

echo; echo "SUMMARY: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
