#!/usr/bin/env bash
# kubectl login through Keycloak (M5 rebuild). Real logins through the Keycloak pages; the API server
# validates the ID token itself (structured AuthenticationConfiguration).
#   1. kubelogin end to end (the persona kubeconfigs people use), developer and analyst (TOTP)
#   2. what each identity may do (RBAC groups come from the Keycloak "groups" claim)
#   3. refused: no TOTP, a token for another client, a token after it expired
#   4. the API audit log records a refused Secret read with user and groups, never the content
#   5. the break-glass certificate still works
set -u
cd "$(dirname "$0")/../.."
P="$HOME/.sentinelcloud/personas"
W=$(mktemp -d); trap 'rm -rf "$W"; kill $(jobs -p) 2>/dev/null' EXIT
pass=0; fail=0
check() { if [ "$2" = "$3" ]; then printf 'PASS  %-66s %s\n' "$1" "$3"; pass=$((pass+1)); else printf 'FAIL  %-66s expected %s, got %s\n' "$1" "$2" "$3"; fail=$((fail+1)); fi; }
who() { kubectl --kubeconfig "$1" auth whoami -o json 2>&1 | jq -r '.status.userInfo | .username + " " + ([.groups[] | select(startswith("sentinel:"))] | join(","))' 2>/dev/null || echo ERROR; }
can() { kubectl --kubeconfig "$1" auth can-i "${@:2}" 2>/dev/null || true; }
can_sub() { local k=$1 v=$2 r=$3 s=$4; shift 4; kubectl --kubeconfig "$k" auth can-i "$v" "$r" --subresource="$s" "$@" 2>/dev/null || true; }

echo "== 1. kubelogin end to end (browser flow driven headlessly; port 8000 is kubelogin's)"
kl() { # user -> whoami through the persona kubeconfig, kubelogin doing the login
  local user=$1 kc="$W/$1.kl"
  cp "$P/$user.oidc.kubeconfig" "$kc"
  yq -i ".users[0].user.exec.args += [\"--skip-open-browser\", \"--token-cache-dir=$W/cache-$user\"]" "$kc"
  kubectl --kubeconfig "$kc" auth whoami -o json > "$W/$user.out" 2> "$W/$user.err" &
  local pid=$! url=""
  for _ in $(seq 1 40); do url=$(grep -o 'http://localhost:[0-9]*' "$W/$user.err" | head -1); [ -n "$url" ] && break; sleep 0.5; done
  [ -n "$url" ] || { echo "   kubelogin printed no URL: $(head -c 300 "$W/$user.err")"; kill $pid; return; }
  python3 tests/m5/oidc_login.py follow "$url" "$user" | sed 's/^/   /'
  wait $pid
  jq -r '.status.userInfo | .username + " " + ([.groups[] | select(startswith("sentinel:"))] | join(","))' "$W/$user.out" 2>/dev/null || head -c 300 "$W/$user.err"
}
check "kubelogin: developer dana.dev (password)"              "oidc:dana.dev sentinel:developers"           "$(kl dana.dev | tail -1)"
check "kubelogin: analyst sam.analyst (password + TOTP)"      "oidc:sam.analyst sentinel:security-analysts" "$(kl sam.analyst | tail -1)"
check "kubelogin cached the token (second call, no login)"    "oidc:dana.dev sentinel:developers"           "$(timeout 20 kubectl --kubeconfig "$W/dana.dev.kl" auth whoami -o json 2>/dev/null | jq -r '.status.userInfo | .username + " " + ([.groups[] | select(startswith("sentinel:"))] | join(","))')"

echo "== 2. permissions by Keycloak group"
tests/m5/oidc-token-config.sh dana.dev "$W/dev" && tests/m5/oidc-token-config.sh sam.analyst "$W/ana" || echo "   token kubeconfig failed"
DEV="$W/dev"; ANA="$W/ana"
check "dev: create deployments in development"               yes "$(can $DEV create deployments -n development)"
check "dev: get secrets in development"                      no  "$(can $DEV get secrets -n development)"
check "dev: exec in development"                             no  "$(can_sub $DEV create pods exec -n development)"
check "dev: create deployments in production"                no  "$(can $DEV create deployments -n production)"
check "dev: get secrets in production"                       no  "$(can $DEV get secrets -n production)"
r=$(kubectl --kubeconfig $DEV -n production get secret hr-db-app 2>&1); echo "   $r"
check "dev: real 'kubectl get secret hr-db-app -n production'" yes "$(grep -qi forbidden <<<"$r" && echo yes || echo no)"
check "analyst: list pods in production"                     yes "$(can $ANA list pods -n production)"
check "analyst: read NetworkPolicies in production"          yes "$(can $ANA get networkpolicies -n production)"
check "analyst: get secrets in production"                   no  "$(can $ANA get secrets -n production)"
check "analyst: delete pods in production"                   no  "$(can $ANA delete pods -n production)"
check "analyst: exec in production"                          no  "$(can_sub $ANA create pods exec -n production)"

echo "== 3. refused"
python3 tests/m5/oidc_login.py token sam.analyst --no-otp > /dev/null 2> "$W/nootp"; rc=$?; echo "   $(cat "$W/nootp")"
check "analyst without TOTP gets no token (flow stops at OTP)" 3 "$rc"
. tests/m5/lib.sh
T=$(token alice.employee)        # valid Keycloak token, but for client hr-test-cli (aud hr-api)
# a kubeconfig holding ONLY this token: with --token on top of the admin kubeconfig, kubectl would also send
# the admin client certificate and the request would authenticate as the admin (found on the first run)
cp "$DEV" "$W/other"; yq -i ".users[0].user.token = \"$T\"" "$W/other"
r=$(kubectl --kubeconfig "$W/other" auth whoami 2>&1 | head -1); echo "   $r"
check "token issued to another client (aud hr-api) -> 401"   yes "$(grep -qi unauthorized <<<"$r" && echo yes || echo no)"
tok=$(yq '.users[0].user.token' "$DEV"); exp=$(printf %s "$tok" | claims .exp); iat=$(printf %s "$tok" | claims .iat)
echo "   ID token lifetime $((exp - iat)) s; waiting until it has expired..."
check "ID token lifetime is 5 minutes"                       300 "$((exp - iat))"

echo "== 4. API audit log (server node, policy infrastructure/k3d/apiserver/audit-policy.yaml)"
sleep 3
LOG=$(docker exec k3d-sentinel-server-0 sh -c 'cat /var/lib/rancher/k3s/server/logs/audit.log' 2>/dev/null)
ev=$(echo "$LOG" | jq -c 'select(.user.username=="oidc:dana.dev" and .objectRef.resource=="secrets" and .objectRef.name=="hr-db-app" and .objectRef.namespace=="production")' 2>/dev/null | tail -1)
echo "   $(echo "$ev" | jq -c '{verb, user: .user.username, groups: .user.groups, ns: .objectRef.namespace, name: .objectRef.name, level, code: .responseStatus.code, decision: .annotations["authorization.k8s.io/decision"]}' 2>/dev/null)"
check "refused Secret read is in the audit log"              yes "$([ -n "$ev" ] && echo yes || echo no)"
check "  ... with the Keycloak group"                        yes "$(echo "$ev" | jq -e '.user.groups | index("sentinel:developers")' >/dev/null 2>&1 && echo yes || echo no)"
check "  ... decision forbid, HTTP 403"                      "forbid 403" "$(echo "$ev" | jq -r '(.annotations["authorization.k8s.io/decision"]) + " " + (.responseStatus.code|tostring)' 2>/dev/null)"
kubectl -n production get secret hr-db-app -o name >/dev/null
sleep 2
adm=$(docker exec k3d-sentinel-server-0 sh -c 'cat /var/lib/rancher/k3s/server/logs/audit.log' | jq -c 'select(.objectRef.resource=="secrets" and .objectRef.name=="hr-db-app" and .verb=="get" and .responseStatus.code==200)' 2>/dev/null | tail -1)
check "an allowed Secret read is logged at Metadata level"   Metadata "$(echo "$adm" | jq -r .level 2>/dev/null)"
check "  ... and the Secret content is not in the log"       no "$(echo "$adm" | jq -e 'has("responseObject") or has("requestObject")' >/dev/null 2>&1 && echo yes || echo no)"
check "health probes are not logged (/readyz)"               0 "$(echo "$LOG" | jq -r 'select(.requestURI|startswith("/readyz"))|1' 2>/dev/null | wc -l)"

echo "== 5. break-glass certificate"
check "BREAKGLASS-admin.pat (client certificate) still works" "admin.pat sentinel:platform-admins" "$(who "$P/BREAKGLASS-admin.pat.kubeconfig")"

echo "== 3b. expired token"
now=$(date +%s); [ "$exp" -gt "$now" ] && sleep $((exp - now + 10))
r=$(kubectl --kubeconfig "$DEV" auth whoami 2>&1 | head -1); echo "   $r"
check "the same ID token after expiry -> 401"                yes "$(grep -qi unauthorized <<<"$r" && echo yes || echo no)"

echo "SUMMARY: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
