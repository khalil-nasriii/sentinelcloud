#!/usr/bin/env bash
# Live admission tests against the real API server (server-side dry run: the webhooks run, nothing is stored),
# plus one real compliant pod. A throwaway namespace without PSA labels shows Kyverno catching what
# PSA would not; in production both layers apply.
set -u
cd "$(dirname "$0")/../.."
TAG=${TAG:-$(git log -1 --format=%h --abbrev=12 -- applications/hr-api ':!applications/hr-api/chart')}
GOOD_IMG=sentinel-registry:5000/hr-api:$TAG
TNS=admission-test
pass=0; fail=0
kubectl delete ns $TNS --ignore-not-found --wait=true >/dev/null 2>&1   # a previous run may still be terminating
kubectl create ns $TNS >/dev/null

pod() { # ns name image [extra-spec-yaml] [labels yes|no] [secctx good|rw|none] [resources yes|no]
  local ns=$1 name=$2 image=$3 extra=${4:-} labels=${5:-yes} sc=${6:-good} res=${7:-yes}
  echo "apiVersion: v1
kind: Pod
metadata:
  name: $name
  namespace: $ns"
  [ "$labels" = yes ] && echo "  labels: { app.kubernetes.io/name: admission-test, app.kubernetes.io/part-of: sentinelcloud-tests }"
  echo "spec:
  automountServiceAccountToken: false
  securityContext: { runAsNonRoot: true, runAsUser: 10001, seccompProfile: { type: RuntimeDefault } }
$extra
  containers:
    - name: c
      image: $image
      command: [\"python\", \"-c\", \"import time; time.sleep(60)\"]"
  case $sc in
    good) echo "      securityContext: { allowPrivilegeEscalation: false, readOnlyRootFilesystem: true, capabilities: { drop: [ALL] } }";;
    rw)   echo "      securityContext: { allowPrivilegeEscalation: false, capabilities: { drop: [ALL] } }";;
    priv) echo "      securityContext: { privileged: true }";;
  esac
  [ "$res" = yes ] && echo "      resources: { requests: { cpu: 10m, memory: 32Mi }, limits: { memory: 64Mi } }"
}
expect() { # description expected(denied|admitted) yaml-producing-command...
  local desc=$1 want=$2; shift 2
  local out; out=$("$@" | kubectl apply --dry-run=server -f - 2>&1); local rc=$?
  local got=admitted
  if [ $rc -ne 0 ]; then
    # Count it as a policy denial only if an admission layer said no (not a YAML or typo error).
    if echo "$out" | grep -qE 'admission webhook ".*kyverno|violates PodSecurity'; then got=denied; else got="error (not a policy denial)"; fi
  fi
  if [ "$got" = "$want" ]; then echo "PASS  $desc -> $got"; pass=$((pass+1)); else echo "FAIL  $desc -> $got (wanted $want)"; fail=$((fail+1)); fi
  echo "      $out" | head -3
}
deploy_latest() { echo "apiVersion: apps/v1
kind: Deployment
metadata: { name: latest-deploy, namespace: production, labels: { app.kubernetes.io/name: latest-deploy, app.kubernetes.io/part-of: sentinelcloud-tests } }
spec:
  selector: { matchLabels: { app.kubernetes.io/name: latest-deploy } }
  template:
    metadata: { labels: { app.kubernetes.io/name: latest-deploy, app.kubernetes.io/part-of: sentinelcloud-tests } }
    spec:
      securityContext: { runAsNonRoot: true, runAsUser: 10001, seccompProfile: { type: RuntimeDefault } }
      containers:
        - name: c
          image: sentinel-registry:5000/hr-api:latest
          securityContext: { allowPrivilegeEscalation: false, readOnlyRootFilesystem: true, capabilities: { drop: [ALL] } }
          resources: { requests: { cpu: 10m, memory: 32Mi }, limits: { memory: 64Mi } }"; }

echo "== Kyverno alone (namespace without PSA enforcement)"
expect "privileged pod"                         denied   pod $TNS priv $GOOD_IMG "" yes priv
expect "hostNetwork pod"                        denied   pod $TNS hostnet $GOOD_IMG "  hostNetwork: true"
expect "hostPath volume"                        denied   pod $TNS hostpath $GOOD_IMG "  volumes: [{ name: h, hostPath: { path: /etc } }]"
expect "pod without requests/limits"            denied   pod $TNS nolimits $GOOD_IMG "" yes good no
expect "docker.io/nginx:latest"                 denied   pod $TNS latest docker.io/library/nginx:latest
echo "== production / development (PSA restricted + Kyverno)"
expect "sentinel-registry ...:latest in development"  denied   pod development latest sentinel-registry:5000/hr-api:latest
expect "docker.io/nginx:1.29 in production"     denied   pod production dockerhub docker.io/library/nginx:1.29
expect "writable root filesystem in production" denied   pod production rwfs $GOOD_IMG "" yes rw
expect "no ownership labels in production"      denied   pod production nolabels $GOOD_IMG "" no
expect "Deployment with :latest (autogen rule)" denied   deploy_latest
expect "no resources in development (LimitRange fills defaults first)" admitted pod development defaults $GOOD_IMG "" yes good no
expect "compliant pod in production"            admitted pod production compliant $GOOD_IMG
echo "== a real compliant pod is created and becomes Ready"
pod production compliant-real $GOOD_IMG | kubectl apply -f - >/dev/null && \
  kubectl -n production wait --for=condition=Ready pod/compliant-real --timeout=90s && kubectl -n production delete pod compliant-real --wait=false >/dev/null
kubectl delete ns $TNS --wait=false >/dev/null
echo "SUMMARY: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
