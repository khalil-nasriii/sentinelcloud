#!/usr/bin/env bash
# Data survives (1) deleting the API pod and (2) deleting the PostgreSQL primary pod (its PVC is kept).
set -u
NS=${NS:-development}
HOST=hr-dev.localhost
CA="$HOME/.sentinelcloud/sentinel-root-ca.crt"
CURL=(curl -sS --cacert "$CA" --resolve "$HOST:8443:127.0.0.1")
. "$(dirname "$0")/../m5/lib.sh"   # since M5: a real Keycloak token (TOTP from the stored seed)
HRA=$(token hr.admin)
snapshot() { "${CURL[@]}" -H "Authorization: Bearer $HRA" "https://$HOST:8443/api/v1/employees" \
  | jq -c '{count: length, alice_salary: (.[] | select(.username=="alice.employee") | .salary)}'; }
audit_count() { kubectl -n $NS exec hr-db-1 -c postgres -- psql -U postgres -d app -tAc "select count(*) from audit_log"; }

echo "== before"; B=$(snapshot); echo "$B"; echo "audit rows: $(audit_count)"
kubectl -n $NS get pvc

echo "== 1) delete the API pod"
kubectl -n $NS delete pod -l app.kubernetes.io/name=hr-api --wait=true
kubectl -n $NS rollout status deploy/hr-api --timeout=180s
for i in $(seq 1 30); do [ "$("${CURL[@]}" -o /dev/null -w '%{http_code}' "https://$HOST:8443/readyz")" = 200 ] && break; sleep 2; done
A1=$(snapshot); echo "$A1"

echo "== 2) delete the PostgreSQL primary pod (CNPG recreates it on the same PVC)"
PVC_UID_BEFORE=$(kubectl -n $NS get pvc hr-db-1 -o jsonpath='{.metadata.uid}')
t0=$(date +%s)
kubectl -n $NS delete pod hr-db-1 --wait=true
until kubectl -n $NS get cluster hr-db -o jsonpath='{.status.phase}' 2>/dev/null | grep -q "Cluster in healthy state" \
      && kubectl -n $NS get pod hr-db-1 >/dev/null 2>&1; do sleep 3; done
kubectl -n $NS wait --for=condition=Ready pod/hr-db-1 --timeout=180s
echo "DB recovery seconds: $(( $(date +%s)-t0 ))"
for i in $(seq 1 30); do [ "$("${CURL[@]}" -o /dev/null -w '%{http_code}' "https://$HOST:8443/readyz")" = 200 ] && break; sleep 2; done
A2=$(snapshot); echo "$A2"
PVC_UID_AFTER=$(kubectl -n $NS get pvc hr-db-1 -o jsonpath='{.metadata.uid}')
echo "audit rows: $(audit_count)"

[ "$B" = "$A1" ] && echo "PASS data unchanged after API pod deletion" || echo "FAIL after API pod deletion"
[ "$B" = "$A2" ] && echo "PASS data unchanged after PostgreSQL pod deletion" || echo "FAIL after PostgreSQL pod deletion"
[ "$PVC_UID_BEFORE" = "$PVC_UID_AFTER" ] && echo "PASS same PVC reused ($PVC_UID_AFTER)" || echo "FAIL PVC changed"

echo "== quota still respected"
kubectl -n $NS describe resourcequota ${NS}-quota | sed -n '1,20p'
