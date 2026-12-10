#!/usr/bin/env bash
# M5 NetworkPolicy additions: who may reach Keycloak and Vault. Same harness as tests/m4/netpol.sh
# (compliant probe pods, harmless TCP connects only).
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

echo "== setup"
probe_pod development m5-probe; probe_pod production m5-probe
kubectl -n development wait --for=condition=Ready pod/m5-probe --timeout=120s >/dev/null
kubectl -n production wait --for=condition=Ready pod/m5-probe --timeout=120s >/dev/null
API_DEV=$(kubectl -n development get pod -l app.kubernetes.io/name=hr-api -o name | head -1 | cut -d/ -f2)
API_PROD=$(kubectl -n production get pod -l app.kubernetes.io/name=hr-api -o name | head -1 | cut -d/ -f2)
KC=keycloak.identity.svc.cluster.local; VLT=vault.security.svc.cluster.local
KCPOD=$(kubectl -n identity get pod -l app.kubernetes.io/name=keycloak -o jsonpath='{.items[0].status.podIP}')

echo "== Keycloak (identity)"
check "prod hr-api -> keycloak:8080 (JWKS)"               OPEN    "$(tcp production $API_PROD/api $KC 8080)"
check "dev hr-api -> keycloak:8080 (JWKS)"                OPEN    "$(tcp development $API_DEV/api $KC 8080)"
check "prod other pod -> keycloak:8080"                   BLOCKED "$(tcp production m5-probe $KC 8080)"
check "prod hr-api -> keycloak pod :9000 (management)"    BLOCKED "$(tcp production $API_PROD/api $KCPOD 9000)"
check "prod hr-api -> keycloak-db:5432"                   BLOCKED "$(tcp production $API_PROD/api keycloak-db-rw.identity.svc.cluster.local 5432)"

echo "== Vault (security)"
check "prod hr-api pod (agent) -> vault:8200"             OPEN    "$(tcp production $API_PROD/api $VLT 8200)"
check "dev hr-api pod (agent) -> vault:8200"              OPEN    "$(tcp development $API_DEV/api $VLT 8200)"
check "dev other pod -> vault:8200"                       BLOCKED "$(tcp development m5-probe $VLT 8200)"
check "prod other pod -> vault:8200"                      BLOCKED "$(tcp production m5-probe $VLT 8200)"
check "prod hr-api -> vault cluster port 8201"            BLOCKED "$(tcp production $API_PROD/api vault-0.vault-internal.security.svc.cluster.local 8201)"

echo "== still blocked: internet and the other environment"
check "prod hr-api -> 1.1.1.1:443"                        BLOCKED "$(tcp production $API_PROD/api 1.1.1.1 443)"
check "dev hr-api -> PROD database :5432"                 BLOCKED "$(tcp development $API_DEV/api hr-db-rw.production.svc.cluster.local 5432)"

kubectl -n development delete pod m5-probe --wait=false >/dev/null; kubectl -n production delete pod m5-probe --wait=false >/dev/null
echo "SUMMARY: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
