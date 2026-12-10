#!/usr/bin/env bash
# Production persistence under default-deny + Kyverno Enforce. Production accepts only OIDC tokens (M5),
# so data is compared directly in PostgreSQL; /readyz proves the app reconnects through its NetworkPolicy.
set -u
NS=production
CA="$HOME/.sentinelcloud/sentinel-root-ca.crt"
q() { kubectl -n $NS exec hr-db-1 -c postgres -- psql -U postgres -d app -tAc "$1"; }
snap() { q "select count(*) || ':' || sum(salary) || ':' || (select count(*) from audit_log) from employees"; }
ready() { curl -s -o /dev/null -w '%{http_code}' --cacert "$CA" --resolve hr.localhost:8443:127.0.0.1 https://hr.localhost:8443/readyz; }
B=$(snap); echo "before: employees:salary_sum:audit_rows = $B"
PVC1=$(kubectl -n $NS get pvc hr-db-1 -o jsonpath='{.metadata.uid}')
t0=$(date +%s)
kubectl -n $NS delete pod hr-db-1 --wait=true
until kubectl -n $NS get pod hr-db-1 >/dev/null 2>&1; do sleep 2; done
kubectl -n $NS wait --for=condition=Ready pod/hr-db-1 --timeout=240s
for i in $(seq 1 40); do [ "$(ready)" = 200 ] && break; sleep 2; done
echo "recovery seconds (pod deleted -> API ready): $(( $(date +%s)-t0 ))"
A=$(snap); echo "after:  employees:salary_sum:audit_rows = $A"
[ "$B" = "$A" ] && echo "PASS data unchanged after PostgreSQL primary deletion" || echo "FAIL data changed"
[ "$PVC1" = "$(kubectl -n $NS get pvc hr-db-1 -o jsonpath='{.metadata.uid}')" ] && echo "PASS same PVC reused" || echo "FAIL PVC changed"
[ "$(ready)" = 200 ] && echo "PASS prod /readyz 200 after restart (app -> DB allowed by NetworkPolicy)" || echo "FAIL /readyz"
echo "cluster: $(kubectl -n $NS get cluster hr-db -o jsonpath='{.status.phase}')"
