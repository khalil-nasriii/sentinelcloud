#!/usr/bin/env bash
# Live tests for admission-time image signature verification (verify-image-signatures-*).
# Server-side dry runs only (nothing is created), except a temporary namespace + policy for the wrong-signer case,
# which are removed at the end. Test pods are otherwise fully compliant, so only the signature policy can refuse.
set -u
cd "$(dirname "$0")/../.."
pass=0; fail=0
SIGNED=$(tests/lib/hr-image.sh values prod)                  # ghcr.io/<owner>/hr-api:<tag>@sha256:...
BYTAG=${SIGNED%@*}                                           # same image, tag only
TAG=${BYTAG##*:}
LOCAL=sentinel-registry:5000/hr-api:06956de77e3d             # same code built on this PC: never signed
LDIG=$(curl -sI -H 'Accept: application/vnd.oci.image.index.v1+json, application/vnd.oci.image.manifest.v1+json, application/vnd.docker.distribution.manifest.v2+json' \
  http://127.0.0.1:5001/v2/hr-api/manifests/06956de77e3d | tr -d '\r' | awk -F': ' 'tolower($1)=="docker-content-digest"{print $2}')
LOCALD=$LOCAL@$LDIG                                          # ... pinned by digest, so only the missing signature counts
TNS=sig-test
check() { if [ "$2" = "$3" ]; then echo "PASS  $1 ($3)"; pass=$((pass+1)); else echo "FAIL  $1 (expected $2, got $3)"; fail=$((fail+1)); fi; }
pod() { # ns image
  cat <<EOF
apiVersion: v1
kind: Pod
metadata:
  name: sig-test
  namespace: $1
  labels: { app.kubernetes.io/name: sig-test, app.kubernetes.io/part-of: sentinelcloud-tests }
spec:
  automountServiceAccountToken: false
  securityContext: { runAsNonRoot: true, runAsUser: 10001, seccompProfile: { type: RuntimeDefault } }
  containers:
    - name: c
      image: $2
      command: ["python", "-c", "import time; time.sleep(60)"]
      securityContext: { allowPrivilegeEscalation: false, readOnlyRootFilesystem: true, capabilities: { drop: [ALL] } }
      resources: { requests: { cpu: 10m, memory: 32Mi }, limits: { memory: 64Mi } }
EOF
}
deploy() { # ns image
  cat <<EOF
apiVersion: apps/v1
kind: Deployment
metadata: { name: sig-test, namespace: $1, labels: { app.kubernetes.io/name: sig-test, app.kubernetes.io/part-of: sentinelcloud-tests } }
spec:
  selector: { matchLabels: { app.kubernetes.io/name: sig-test } }
  template:
    metadata: { labels: { app.kubernetes.io/name: sig-test, app.kubernetes.io/part-of: sentinelcloud-tests } }
    spec:
      automountServiceAccountToken: false
      securityContext: { runAsNonRoot: true, runAsUser: 10001, seccompProfile: { type: RuntimeDefault } }
      containers:
        - name: c
          image: $2
          securityContext: { allowPrivilegeEscalation: false, readOnlyRootFilesystem: true, capabilities: { drop: [ALL] } }
          resources: { requests: { cpu: 10m, memory: 32Mi }, limits: { memory: 64Mi } }
EOF
}
expect() { # description want(admitted|denied) policy-name-fragment generator args...
  local desc=$1 want=$2 pol=$3; shift 3
  local out got=admitted t0=$(date +%s%N)
  out=$("$@" | kubectl apply --dry-run=server -f - 2>&1) || {
    if grep -q "$pol" <<<"$out"; then got=denied; else got="error: $(tr -s '\n ' ' ' <<<"$out" | head -c 220)"; fi; }
  local ms=$(( ($(date +%s%N) - t0) / 1000000 ))
  check "$desc -> $got [${ms} ms]" "$want" "$got"
  [ "$got" = denied ] && tr -s '\n ' ' ' <<<"$out" | sed -E 's/.*(denied the request|denied):? ?//' | cut -c1-900 | sed 's/^/      reason: /'
  grep -i warning <<<"$out" | head -1 | cut -c1-200 | sed 's/^/      /'
  return 0
}

echo "== policy state"
kubectl get imagevalidatingpolicies -o custom-columns=POLICY:.metadata.name,ACTIONS:.spec.validationActions,FAILURE:.spec.failurePolicy,READY:.status.conditionStatus.ready | sed 's/^/   /'
echo "   signed image under test: $SIGNED"
echo "== production (Deny)"
expect "signed by our CI, pinned by digest"            admitted verify-image-signatures-production pod production "$SIGNED"
expect "same signed image by tag only (no digest)"     denied   verify-image-signatures-production pod production "$BYTAG"
expect "same code built locally, unsigned (by tag)"    denied   verify-image-signatures-production pod production "$LOCAL"
expect "same code built locally, unsigned, by digest"  denied   verify-image-signatures-production pod production "$LOCALD"
expect "Deployment with the unsigned image (autogen)"  denied   verify-image-signatures-production deploy production "$LOCAL"
expect "Deployment with the signed image"              admitted verify-image-signatures-production deploy production "$SIGNED"
echo "== development (Audit only: admitted, reported)"
expect "unsigned local image in development"           admitted verify-image-signatures-development pod development "$LOCAL"

echo "== wrong signer: a copy of the production policy that trusts another identity (temporary namespace $TNS)"
kubectl delete ns $TNS --ignore-not-found --wait=true >/dev/null 2>&1; kubectl create ns $TNS >/dev/null
kubectl get imagevalidatingpolicy verify-image-signatures-production -o yaml \
  | yq 'del(.status) | del(.metadata.uid) | del(.metadata.resourceVersion) | del(.metadata.creationTimestamp) | del(.metadata.generation) | del(.metadata.managedFields) | del(.metadata.annotations."kubectl.kubernetes.io/last-applied-configuration")
        | .metadata.name = "sig-test-wrong-signer" | .spec.validationActions = ["Deny"] | .spec.evaluation.background.enabled = false
        | .spec.matchConditions[0].expression = "object.metadata.namespace == \"sig-test\""
        | .spec.attestors[0].cosign.keyless.identities[0].subject |= sub("@refs/heads/main$", "@refs/heads/release")' \
  | kubectl apply -f - >/dev/null
for i in $(seq 1 30); do [ "$(kubectl get imagevalidatingpolicy sig-test-wrong-signer -o jsonpath='{.status.conditionStatus.ready}')" = true ] && break; sleep 2; done
sleep 5
echo "   trusted identity in the copy: $(kubectl get imagevalidatingpolicy sig-test-wrong-signer -o jsonpath='{.spec.attestors[0].cosign.keyless.identities[0].subject}')"
expect "our signed image, but signer is not the trusted identity" denied sig-test-wrong-signer pod $TNS "$SIGNED"
kubectl delete imagevalidatingpolicy sig-test-wrong-signer --wait=true >/dev/null
kubectl delete ns $TNS --wait=false >/dev/null

echo "== what runs"
for ns in production development; do
  imgs=$(kubectl -n $ns get pods -l app.kubernetes.io/name=hr-api -o jsonpath='{range .items[*]}{range .spec.containers[*]}{.image}{"\n"}{end}{range .spec.initContainers[*]}{.image}{"\n"}{end}{end}' | grep hr-api | sort -u)
  check "$ns hr-api pods run only the signed digest" "$SIGNED" "$imgs"
done
v=$(kubectl get policyreports -A -o json | jq '[.items[].results[]? | select((.policy // "" | startswith("verify-image-signatures")) and .result != "pass")] | length')
p=$(kubectl get policyreports -A -o json | jq '[.items[].results[]? | select((.policy // "" | startswith("verify-image-signatures")) and .result == "pass")] | length')
check "policy reports: no failing signature results ($p passing)" 0 "$v"
echo "== result: $pass passed, $fail failed"
[ $fail -eq 0 ]
