#!/usr/bin/env bash
# Live test of the break-glass alert (INC-2026-12-11-01 follow-up 4):
#   positive: exec into sec-lab/lab-target with the break-glass certificate of admin.pat
#             -> counter loki_process_custom_breakglass_exec_total{user="admin.pat"} -> BreakGlassExec in Alertmanager
#   negative: exec with a ServiceAccount token (not a certificate) -> NOT counted
# Prometheus and Alertmanager are reached from a short-lived probe pod in "monitoring" (NetworkPolicies block the
# API-server proxy). The temporary ServiceAccount, Role, RoleBinding and probe are deleted at the end; the token
# lives 10 minutes.
set -u
cd "$(dirname "$0")/../.."
export PATH="$HOME/.local/bin:$PATH"
pass=0; fail=0
check() { if [ "$3" = "$2" ]; then echo "PASS  $1 ($3)"; pass=$((pass+1)); else echo "FAIL  $1 (expected $2, got $3)"; fail=$((fail+1)); fi; }
KC="$HOME/.sentinelcloud/personas/BREAKGLASS-admin.pat.kubeconfig"
IMG=$(kubectl -n production get deploy hr-api -o jsonpath='{.spec.template.spec.containers[?(@.name=="api")].image}')
MON=monitoring.svc.cluster.local
pod=$(kubectl -n sec-lab get pods -l app.kubernetes.io/name=lab-target -o jsonpath='{.items[0].metadata.name}')

kubectl -n monitoring delete pod bg-probe --ignore-not-found --wait=true >/dev/null   # a previous run's probe may still be terminating
cat <<EOF | kubectl apply -f - >/dev/null
apiVersion: v1
kind: Pod
metadata:
  name: bg-probe
  namespace: monitoring
  labels: { app.kubernetes.io/name: bg-probe, app.kubernetes.io/part-of: sentinelcloud-tests }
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
kubectl -n monitoring wait --for=condition=Ready pod/bg-probe --timeout=120s >/dev/null
get() { kubectl -n monitoring exec bg-probe -- python -c "
import sys,urllib.request
sys.stdout.write(urllib.request.urlopen(sys.argv[1],timeout=10).read().decode())" "$1" 2>/dev/null; }
promq() { get "http://kps-kube-prometheus-stack-prometheus.$MON:9090/api/v1/query?query=$(jq -rn --arg q "$1" '$q|@uri')"; }
count() { promq "sum(loki_process_custom_breakglass_exec_total{user=\"$1\"})" | jq -r '.data.result[0].value[1] // "none"'; }
am() { get "http://kps-kube-prometheus-stack-alertmanager.$MON:9093/api/v2/alerts?filter=$(jq -rn --arg q 'alertname="BreakGlassExec"' '$q|@uri')"; }

echo "== wiring"
check "Prometheus scrapes the audit shipper" 1 "$(promq 'count(up{namespace="runtime-security", service="audit-shipper"} == 1)' | jq -r '.data.result[0].value[1] // "0"')"
check "rule BreakGlassExec loaded" 1 "$(get "http://kps-kube-prometheus-stack-prometheus.$MON:9090/api/v1/rules" | jq '[.data.groups[].rules[] | select(.name=="BreakGlassExec")] | length')"

echo "== negative: exec with a ServiceAccount token"
kubectl -n sec-lab create serviceaccount bg-test >/dev/null
kubectl -n sec-lab create role bg-test-exec --verb=get,create --resource=pods,pods/exec >/dev/null
kubectl -n sec-lab create rolebinding bg-test-exec --role=bg-test-exec --serviceaccount=sec-lab:bg-test >/dev/null
tmp=$(mktemp -d); chmod 700 "$tmp"
server=$(kubectl config view --minify -o jsonpath='{.clusters[0].cluster.server}')
kubectl config view --minify --raw -o jsonpath='{.clusters[0].cluster.certificate-authority-data}' | base64 -d > "$tmp/ca.crt"
kubectl -n sec-lab create token bg-test --duration=10m > "$tmp/token"
kubectl --kubeconfig=/dev/null --server="$server" --certificate-authority="$tmp/ca.crt" --token="$(cat "$tmp/token")" \
  -n sec-lab exec "$pod" -c app -- id >/dev/null 2>&1
check "exec with the ServiceAccount token works (so the negative test means something)" 0 "$?"
rm -rf "$tmp"

echo "== positive: exec with the break-glass certificate of admin.pat"
before=$(count admin.pat)
start=$(date -u +%FT%TZ)
kubectl --kubeconfig "$KC" -n sec-lab exec "$pod" -c app -- id >/dev/null
echo "   cert exec exit=$? at $start (counter before: $before)"

# First the counter (scrape every 30 s), then the alert: an earlier exec within 5 minutes may already have it firing,
# so the alert is only checked once this exec is counted.
echo "   waiting for the counter (scrape 30 s), then the alert (rule evaluation + Alertmanager); up to 3 minutes"
got=no; a='[]'; t0=$SECONDS; after=$before
for _ in $(seq 1 18); do
  sleep 10
  after=$(count admin.pat)
  awk -v a="$after" -v b="$before" 'BEGIN{ if (b=="none") b=0; exit !(a+0>b+0) }' || continue
  a=$(am); a=${a:-[]}
  [ "$(jq '[.[] | select(.labels.user=="admin.pat")] | length' <<<"$a" 2>/dev/null || echo 0)" -ge 1 ] && { got=yes; break; }
done
echo "   counter and alert seen after $((SECONDS-t0)) s"
check "counter for admin.pat went up ($before -> $after)" yes "$(awk -v a="$after" -v b="$before" 'BEGIN{ if (b=="none") b=0; print (a+0>b+0)?"yes":"no"}')"
check "BreakGlassExec{user=admin.pat} in Alertmanager" yes "$got"
check "routed to receiver security" security "$(jq -r '[.[] | select(.labels.user=="admin.pat")][0].receivers[0].name // "none"' <<<"$a")"
check "the ServiceAccount exec was not counted" none "$(count "system:serviceaccount:sec-lab:bg-test")"
check "no ServiceAccount or Keycloak (oidc:) user in the break-glass counter" 0 \
  "$(promq 'count(loki_process_custom_breakglass_exec_total{user=~"system:serviceaccount:.*|oidc:.*"}) or vector(0)' | jq -r '.data.result[0].value[1]')"

echo "   series now:"
promq 'loki_process_custom_breakglass_exec_total' | jq -r '.data.result[] | "     user=\(.metric.user) \(.metric.subresource) = \(.value[1])"'

echo "== cleanup"
kubectl -n sec-lab delete rolebinding/bg-test-exec role/bg-test-exec serviceaccount/bg-test >/dev/null && echo "   temporary ServiceAccount, Role, RoleBinding deleted"
kubectl -n monitoring delete pod bg-probe --wait=false >/dev/null && echo "   probe pod deleted"
echo "== result: $pass passed, $fail failed"
[ $fail -eq 0 ]
