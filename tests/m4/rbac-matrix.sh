#!/usr/bin/env bash
# RBAC matrix: expected vs actual for every persona, using the persona's own kubeconfig (real
# certificate authentication, not impersonation). App ServiceAccounts are checked by impersonation.
set -u
D=${PERSONA_DIR:-$HOME/.sentinelcloud/personas}
# Since the M5 rebuild developers and analysts log in through Keycloak: pass kubeconfigs holding their
# OIDC tokens (tests/m5/oidc-token-config.sh). The admin row uses the break-glass certificate.
DEV=${DEV_KUBECONFIG:-$D/dev.dana.kubeconfig}; ANA=${ANA_KUBECONFIG:-$D/analyst.sam.kubeconfig}; ADM="$D/BREAKGLASS-admin.pat.kubeconfig"
for f in "$DEV" "$ANA" "$ADM"; do [ -f "$f" ] || { echo "missing $f: run make personas"; exit 1; }; done
pass=0; fail=0
printf '%-10s %-8s %-36s %-12s %-8s %-8s %s\n' PERSONA VERB RESOURCE NAMESPACE EXPECTED ACTUAL RESULT
row() { # label kubeconfig|sa:<ns>:<name> verb resource ns expected
  local label=$1 who=$2 verb=$3 res=$4 ns=$5 want=$6 args shown=$4
  if [[ $who == sa:* ]]; then IFS=: read -r _ sns sname <<<"$who"; args=(--as="system:serviceaccount:$sns:$sname")
  else args=(--kubeconfig "$who"); fi
  if [ "$ns" = "*" ]; then args+=(--all-namespaces); elif [ "$ns" != "-" ]; then args+=(-n "$ns"); fi
  # flags go AFTER the subcommand (--all-namespaces is not a global flag); errors are shown, not hidden
  # "pods/exec" must be passed as resource + --subresource: kubectl reads "pods/exec" as the pod NAMED exec
  # (found in M5: "create pods/exec" said yes while a real exec was Forbidden)
  if [[ $res == */* ]]; then args+=(--subresource="${res#*/}"); res=${res%%/*}; fi
  local got err; got=$(kubectl auth can-i "$verb" "$res" "${args[@]}" 2>"${TMPDIR:-/tmp}/canierr"); got=${got:-no}
  err=$(grep -v '^Warning' "${TMPDIR:-/tmp}/canierr" | head -1); [ -n "$err" ] && got="ERROR:$err"
  local r=PASS; [ "$got" = "$want" ] || r=FAIL
  [ $r = PASS ] && pass=$((pass+1)) || fail=$((fail+1))
  printf '%-10s %-8s %-36s %-12s %-8s %-8s %s\n' "$label" "$verb" "$shown" "$ns" "$want" "$got" "$r"
}
echo "== identities"
for f in "$DEV" "$ANA" "$ADM"; do kubectl --kubeconfig "$f" auth whoami -o jsonpath='{.status.userInfo.username} groups={.status.userInfo.groups}{"\n"}'; done
echo
row developer "$DEV" create deployments            development yes
row developer "$DEV" delete pods                   development yes
row developer "$DEV" get    secrets                development no   # M5: was yes (built-in edit)
row developer "$DEV" create pods/exec              development no   # M5: was yes
row developer "$DEV" get    pods                   production  yes
row developer "$DEV" get    pods/log               production  yes
row developer "$DEV" get    secrets                production  no
row developer "$DEV" create deployments            production  no
row developer "$DEV" delete pods                   production  no
row developer "$DEV" create pods/exec              production  no
row developer "$DEV" create pods/portforward       production  no
row developer "$DEV" get    pods                   kube-system no
row developer "$DEV" get    secrets                security    no
row developer "$DEV" list   nodes                  -           no
row developer "$DEV" delete validatingpolicies.policies.kyverno.io - no
row developer "$DEV" create clusterrolebindings    -           no
row developer "$DEV" delete networkpolicies        development no   # M5: was yes
row analyst   "$ANA" list   pods                   "*"         yes
row analyst   "$ANA" get    pods/log               kube-system yes
row analyst   "$ANA" list   events                 production  yes
row analyst   "$ANA" list   networkpolicies        "*"         yes
row analyst   "$ANA" list   policyreports.wgpolicyk8s.io production yes
row analyst   "$ANA" list   validatingpolicies.policies.kyverno.io - yes
row analyst   "$ANA" get    secrets                production  no
row analyst   "$ANA" get    secrets                kube-system no
row analyst   "$ANA" list   secrets                "*"         no
row analyst   "$ANA" create pods/exec              production  no
row analyst   "$ANA" delete pods                   development no
row analyst   "$ANA" update validatingpolicies.policies.kyverno.io - no
row analyst   "$ANA" get    configmaps             production  no
row admin     "$ADM" "*"    "*"                    "*"         yes
row admin     "$ADM" get    secrets                production  yes
row hr-api-sa sa:production:hr-api  get    secrets     production no
row hr-api-sa sa:production:hr-api  list   pods        production no
row hr-api-sa sa:production:hr-api  get    configmaps  production no
row hr-api-sa sa:development:hr-api create pods        development no
row hr-api-sa sa:development:hr-api get    secrets     development no
row anon      sa:kube-system:does-not-exist list pods  production no
echo
echo "== real requests (not just can-i): the exact denial messages"
kubectl --kubeconfig "$DEV" -n production get secret hr-db-app 2>&1 | head -1
kubectl --kubeconfig "$DEV" -n production delete pod -l app.kubernetes.io/name=hr-api --dry-run=server 2>&1 | head -1
kubectl --kubeconfig "$ANA" -n production get secret hr-db-app 2>&1 | head -1
kubectl --kubeconfig "$DEV" -n development get pods -o name | head -2
kubectl --kubeconfig "$ANA" get pods -A --no-headers | wc -l | sed 's/^/analyst sees pods cluster-wide: /'
echo
echo "== hr-api ServiceAccount has no bindings at all"
kubectl get rolebindings,clusterrolebindings -A -o json | jq -r '.items[] | select(any(.subjects[]?; .kind=="ServiceAccount" and .name=="hr-api")) | .metadata.name' | sed 's/^/binding: /' ; echo "(none above = no bindings)"
echo "SUMMARY: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
