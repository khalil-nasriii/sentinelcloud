#!/usr/bin/env bash
# Live tests for restrict-sa-token-automount (INC-2026-12-11-01 follow-up 3): server-side dry runs, nothing is
# created. Pods are otherwise fully compliant, so only this policy can refuse them.
set -u
cd "$(dirname "$0")/../.."
pass=0; fail=0
TAG=$(kubectl -n production get deploy hr-api -o jsonpath='{.spec.template.spec.containers[?(@.name=="api")].image}' | sed 's/.*://')
pod() { # ns sa automount(true|false|unset)
  cat <<EOF
apiVersion: v1
kind: Pod
metadata:
  name: token-policy-test
  namespace: $1
  labels: { app.kubernetes.io/name: token-policy-test, app.kubernetes.io/part-of: sentinelcloud-tests }
spec:
  serviceAccountName: $2
$( [ "$3" != unset ] && echo "  automountServiceAccountToken: $3" )
  securityContext: { runAsNonRoot: true, runAsUser: 10001, seccompProfile: { type: RuntimeDefault } }
  containers:
    - name: c
      image: sentinel-registry:5000/hr-api:$TAG
      command: ["python", "-c", "import time; time.sleep(60)"]
      securityContext: { allowPrivilegeEscalation: false, readOnlyRootFilesystem: true, capabilities: { drop: [ALL] } }
      resources: { requests: { cpu: 10m, memory: 32Mi }, limits: { memory: 64Mi } }
EOF
}
expect() { # description want(admitted|denied) ns sa automount
  local out got=admitted
  out=$(pod "$3" "$4" "$5" | kubectl apply --dry-run=server -f - 2>&1) || {
    if grep -q 'restrict-sa-token-automount' <<<"$out"; then got=denied; else got="error: $(head -c 200 <<<"$out")"; fi; }
  if [ "$got" = "$2" ]; then echo "PASS  $1 -> $got"; pass=$((pass+1)); else echo "FAIL  $1 -> $got (wanted $2)"; fail=$((fail+1)); fi
}
echo "== policy state"
echo "   $(kubectl get validatingpolicy restrict-sa-token-automount -o jsonpath='{.metadata.name} actions={.spec.validationActions} ready={.status.conditionStatus.ready}')"
echo "== admission (server-side dry run)"
expect "production, SA hr-api, automount false"          admitted production hr-api false
expect "production, SA hr-api, field not set"            denied   production hr-api unset
expect "development, SA default, automount true"         denied   development default true
expect "sec-lab, SA lab-target, automount true (the INC mistake)" denied sec-lab lab-target true
expect "development, SA hr-db (CNPG allow-list), not set" admitted development hr-db unset
expect "monitoring is out of scope, not set"             admitted monitoring default unset
echo "== existing workloads still compliant (background scan)"
v=$(kubectl get policyreports -A -o json | jq '[.items[].results[]? | select(.policy=="restrict-sa-token-automount" and .result!="pass")] | length')
if [ "$v" = 0 ]; then echo "PASS  no violations in policy reports"; pass=$((pass+1)); else echo "FAIL  $v violations"; fail=$((fail+1)); fi
echo "== result: $pass passed, $fail failed"
[ $fail -eq 0 ]
