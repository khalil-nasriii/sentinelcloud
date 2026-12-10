#!/usr/bin/env bash
# M4 NetworkPolicy tests. Probe pods are fully policy-compliant (they use the hr-api image with a sleep
# command) so this script still works once Kyverno enforces. Only harmless TCP connects and DNS lookups.
set -u
cd "$(dirname "$0")/../.."
TAG=${TAG:-$(git log -1 --format=%h --abbrev=12 -- applications/hr-api ':!applications/hr-api/chart')}
IMG=sentinel-registry:5000/hr-api:$TAG
CA="$HOME/.sentinelcloud/sentinel-root-ca.crt"
pass=0; fail=0
check() { if [ "$2" = "$3" ]; then echo "PASS  $1 ($3)"; pass=$((pass+1)); else echo "FAIL  $1 (expected $2, got $3)"; fail=$((fail+1)); fi; }

probe_pod() { # ns name
  cat <<EOF | kubectl apply -f - >/dev/null
apiVersion: v1
kind: Pod
metadata:
  name: $2
  namespace: $1
  labels: { app.kubernetes.io/name: netpol-probe, app.kubernetes.io/part-of: sentinelcloud-tests }
spec:
  automountServiceAccountToken: false
  securityContext: { runAsNonRoot: true, runAsUser: 10001, runAsGroup: 10001, seccompProfile: { type: RuntimeDefault } }
  containers:
    - name: probe
      image: $IMG
      command: ["python", "-c", "import time; time.sleep(900)"]
      securityContext: { allowPrivilegeEscalation: false, readOnlyRootFilesystem: true, capabilities: { drop: [ALL] } }
      resources: { requests: { cpu: 10m, memory: 32Mi }, limits: { cpu: 100m, memory: 64Mi } }
EOF
}
# tcp NS POD[/CONTAINER] HOST PORT -> OPEN | BLOCKED | NO-DNS
tcp() {
  local ns=$1 target=$2 host=$3 port=$4 c=""
  [[ $target == */* ]] && { c="-c ${target#*/}"; target=${target%/*}; }
  kubectl -n "$ns" exec "$target" $c -- python -c "
import socket,sys
try: ip=socket.gethostbyname('$host')
except Exception: print('NO-DNS'); sys.exit()
s=socket.socket(); s.settimeout(4)
try: s.connect((ip,$port)); print('OPEN')
except Exception: print('BLOCKED')" 2>/dev/null
}
dns() { kubectl -n "$1" exec "$2" -- python -c "import socket; print(socket.gethostbyname('$3'))" >/dev/null 2>&1 && echo RESOLVES || echo FAILS; }

echo "== setup: probe pods in development and production"
probe_pod development netpol-probe; probe_pod production netpol-probe
kubectl -n development wait --for=condition=Ready pod/netpol-probe --timeout=120s >/dev/null
kubectl -n production wait --for=condition=Ready pod/netpol-probe --timeout=120s >/dev/null
API_DEV=$(kubectl -n development get pod -l app.kubernetes.io/name=hr-api -o name | head -1 | cut -d/ -f2)
API_PROD=$(kubectl -n production get pod -l app.kubernetes.io/name=hr-api -o name | head -1 | cut -d/ -f2)

echo "== DNS still works everywhere"
check "dev probe resolves kubernetes.default"            RESOLVES "$(dns development netpol-probe kubernetes.default.svc.cluster.local)"
check "prod probe resolves hr-db-rw.production"          RESOLVES "$(dns production netpol-probe hr-db-rw.production.svc.cluster.local)"

echo "== lateral movement is blocked"
check "dev pod -> PROD database :5432"                   BLOCKED "$(tcp development netpol-probe hr-db-rw.production.svc.cluster.local 5432)"
check "dev pod -> dev database :5432 (not hr-api)"       BLOCKED "$(tcp development netpol-probe hr-db-rw.development.svc.cluster.local 5432)"
check "prod pod -> prod hr-api :8000 (not Traefik)"      BLOCKED "$(tcp production netpol-probe hr-api.production.svc.cluster.local 80)"
check "dev hr-api -> PROD database :5432"                BLOCKED "$(tcp development $API_DEV/api hr-db-rw.production.svc.cluster.local 5432)"

echo "== egress to the internet is blocked"
check "prod pod -> 1.1.1.1:443"                          BLOCKED "$(tcp production netpol-probe 1.1.1.1 443)"
check "prod hr-api -> 1.1.1.1:443"                       BLOCKED "$(tcp production $API_PROD/api 1.1.1.1 443)"
check "dev pod -> k3d registry container :5000"          BLOCKED "$(tcp development netpol-probe sentinel-registry 5000)"

echo "== required paths still work (positive controls)"
check "prod hr-api -> own database :5432"                OPEN "$(tcp production $API_PROD/api hr-db-rw.production.svc.cluster.local 5432)"
check "dev hr-api -> own database :5432"                 OPEN "$(tcp development $API_DEV/api hr-db-rw.development.svc.cluster.local 5432)"
code() { curl -s -o /dev/null -w '%{http_code}' --cacert "$CA" --resolve "$1:8443:127.0.0.1" "https://$1:8443$2"; }
check "Traefik -> prod hr-api /readyz (DB reachable)"   200 "$(code hr.localhost /readyz)"
check "Traefik -> dev hr-api /readyz (DB reachable)"    200 "$(code hr-dev.localhost /readyz)"
check "CNPG operator still manages prod DB"              "Cluster in healthy state" "$(kubectl -n production get cluster hr-db -o jsonpath='{.status.phase}')"

echo "== X-Forwarded-For is only trusted from the pod network (Traefik)"
kubectl -n production exec $API_PROD -c api -- python -c "
import urllib.request
r=urllib.request.Request('http://127.0.0.1:8000/api/v1/me', headers={'X-Forwarded-For':'203.0.113.66'})
try: urllib.request.urlopen(r)
except Exception as e: pass" 2>/dev/null
sleep 1
SPOOF=$(kubectl -n production logs $API_PROD -c api --since=30s | grep '"authenticate"' | grep -c '203.0.113.66')
check "spoofed X-Forwarded-For from an untrusted peer is ignored" 0 "$SPOOF"
curl -s -o /dev/null --cacert "$CA" --resolve hr.localhost:8443:127.0.0.1 -H 'X-Forwarded-For: 198.51.100.7' https://hr.localhost:8443/api/v1/me
sleep 1
VIA=$(kubectl -n production logs -l app.kubernetes.io/name=hr-api -c api --since=30s | grep '"authenticate"' | tail -1 | jq -r .client)
echo "      client recorded for a request through Traefik: $VIA (Traefik appends the real peer; uvicorn takes the right-most)"

kubectl -n development delete pod netpol-probe --wait=false >/dev/null; kubectl -n production delete pod netpol-probe --wait=false >/dev/null
echo "SUMMARY: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
