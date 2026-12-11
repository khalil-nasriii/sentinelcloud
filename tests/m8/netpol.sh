#!/usr/bin/env bash
# M8 tests: monitoring NetworkPolicies, scrape targets, Grafana over HTTPS, Loki ingestion.
# Probe pods reuse the deployed hr-api image (policy-compliant, already in the lab registry). Only TCP connects.
set -u
cd "$(dirname "$0")/../.."
IMG=$(kubectl -n production get deploy hr-api -o jsonpath='{.spec.template.spec.containers[?(@.name=="api")].image}')
CA="$HOME/.sentinelcloud/sentinel-root-ca.crt"
pass=0; fail=0
check() { if [ "$2" = "$3" ]; then echo "PASS  $1 ($3)"; pass=$((pass+1)); else echo "FAIL  $1 (expected $2, got $3)"; fail=$((fail+1)); fi; }

probe_pod() { # ns name [app-label]
  cat <<EOF | kubectl apply -f - >/dev/null
apiVersion: v1
kind: Pod
metadata:
  name: $2
  namespace: $1
  labels: { app.kubernetes.io/name: ${3:-netpol-probe}, app.kubernetes.io/part-of: sentinelcloud-tests }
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
tcp() { # ns pod[/container] host port -> OPEN | BLOCKED | NO-DNS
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
# Prometheus' image is distroless (no shell, no wget): query its API from the probe pod in monitoring.
prom() { kubectl -n monitoring exec netpol-probe -- python -c "
import urllib.request,sys
sys.stdout.write(urllib.request.urlopen('http://kps-kube-prometheus-stack-prometheus.monitoring.svc.cluster.local:9090/api/v1/$1', timeout=10).read().decode())" 2>/dev/null; }

echo "== setup: probe pods in monitoring and development (image $IMG)"
probe_pod monitoring netpol-probe; probe_pod development netpol-probe
# A probe carrying Prometheus' pod label gets exactly Prometheus' NetworkPolicies (Prometheus itself is distroless).
probe_pod monitoring prom-probe prometheus
kubectl -n monitoring wait --for=condition=Ready pod/netpol-probe pod/prom-probe --timeout=120s >/dev/null
kubectl -n development wait --for=condition=Ready pod/netpol-probe --timeout=120s >/dev/null
MON=monitoring.svc.cluster.local
LOKI=$(kubectl -n monitoring get sts loki -o name 2>/dev/null)

echo "== nothing outside the namespace reaches the monitoring backends"
check "dev pod -> Prometheus :9090"                   BLOCKED "$(tcp development netpol-probe kps-kube-prometheus-stack-prometheus.$MON 9090)"
check "dev pod -> Alertmanager :9093"                 BLOCKED "$(tcp development netpol-probe kps-kube-prometheus-stack-alertmanager.$MON 9093)"
check "dev pod -> Grafana :80 (only via Traefik)"     BLOCKED "$(tcp development netpol-probe kps-grafana.$MON 80)"
[ -n "$LOKI" ] && check "dev pod -> Loki :3100 (cannot inject logs)" BLOCKED "$(tcp development netpol-probe loki.$MON 3100)"

echo "== inside monitoring: components talk, but a random pod gets no cluster-wide access"
check "monitoring pod -> Prometheus :9090"            OPEN    "$(tcp monitoring netpol-probe kps-kube-prometheus-stack-prometheus.$MON 9090)"
check "monitoring probe -> prod hr-api :8000 (not Prometheus)" BLOCKED "$(tcp monitoring netpol-probe hr-api.production.svc.cluster.local 80)"
check "monitoring probe -> Kubernetes API (not an API client)" BLOCKED "$(tcp monitoring netpol-probe kubernetes.default.svc.cluster.local 443)"
check "monitoring probe -> internet 1.1.1.1:443"      BLOCKED "$(tcp monitoring netpol-probe 1.1.1.1 443)"

echo "== a pod with Prometheus' label gets Prometheus' paths, and nothing more"
check "prometheus-labelled -> prod hr-api :8000 (scrape)"  OPEN    "$(tcp monitoring prom-probe hr-api.production.svc.cluster.local 80)"
check "prometheus-labelled -> CoreDNS metrics :9153"       OPEN    "$(tcp monitoring prom-probe kube-dns.kube-system.svc.cluster.local 9153)"
check "prometheus-labelled -> prod database :5432"         BLOCKED "$(tcp monitoring prom-probe hr-db-rw.production.svc.cluster.local 5432)"
check "prometheus-labelled -> Vault :8200"                 BLOCKED "$(tcp monitoring prom-probe vault.security.svc.cluster.local 8200)"
check "prometheus-labelled -> internet 1.1.1.1:443"        BLOCKED "$(tcp monitoring prom-probe 1.1.1.1 443)"

echo "== positive controls: every scrape target is up"
targets=$(prom 'targets?state=active')
total=$(jq '.data.activeTargets | length' <<<"$targets")
down=$(jq -r '[.data.activeTargets[] | select(.health != "up")] | length' <<<"$targets")
echo "      $total active targets:"; jq -r '.data.activeTargets | group_by(.labels.job)[] | "        \(.[0].labels.job): \(length) (\([.[] | .health] | unique | join(",")))"' <<<"$targets"
jq -r '.data.activeTargets[] | select(.health != "up") | "        DOWN \(.labels.job) \(.scrapeUrl): \(.lastError)"' <<<"$targets"
check "all scrape targets healthy" 0 "$down"
check "hr-api scraped in production"  1 "$(jq '[.data.activeTargets[] | select(.labels.job=="hr-api" and .labels.namespace=="production" and .health=="up")] | length | if . > 0 then 1 else 0 end' <<<"$targets")"
check "hr-api scraped in development" 1 "$(jq '[.data.activeTargets[] | select(.labels.job=="hr-api" and .labels.namespace=="development" and .health=="up")] | length | if . > 0 then 1 else 0 end' <<<"$targets")"
check "SentinelCloud rules loaded" 6 "$(prom rules | jq '[.data.groups[] | select(.name | startswith("sentinel.")) | .rules[]] | length')"

echo "== Grafana over HTTPS through Traefik (lab CA)"
code() { curl -s -o /dev/null -w '%{http_code}' --cacert "$CA" --resolve "grafana.localhost:8443:127.0.0.1" "https://grafana.localhost:8443$1"; }
check "GET /api/health"                         200 "$(code /api/health)"
check "GET /api/datasources without login"      401 "$(code /api/datasources)"
check "plain HTTP :8080 has no Grafana route"   404 "$(curl -s -o /dev/null -w '%{http_code}' --resolve grafana.localhost:8080:127.0.0.1 http://grafana.localhost:8080/)"

if [ -n "$LOKI" ]; then
  echo "== logs: Loki has recent HR API lines and Kubernetes events"
  # Make our own refused request instead of relying on earlier traffic (the first M7 regression run found 0
  # denied lines in the window simply because nobody had been refused for 30 minutes).
  curl -s -o /dev/null --cacert "$CA" --resolve hr.localhost:8443:127.0.0.1 https://hr.localhost:8443/api/v1/me
  sleep 20   # Alloy -> Loki ingestion delay
  lq() { kubectl -n monitoring exec netpol-probe -- python -c "
import json,urllib.request,urllib.parse,time
q=urllib.parse.urlencode({'query':'$1','start':str(int((time.time()-1800)*1e9)),'limit':'5000'})
r=json.load(urllib.request.urlopen('http://loki.$MON:3100/loki/api/v1/query_range?'+q))
print(sum(len(s['values']) for s in r['data']['result']))" 2>/dev/null; }
  n=$(lq '{app=\"hr-api\", container=\"api\"}');            check "HR API log lines in the last 30 min > 0" yes "$([ "${n:-0}" -gt 0 ] && echo yes || echo "no ($n)")"
  n=$(lq '{job=\"kubernetes-events\"}');                     check "Kubernetes events in the last 30 min > 0" yes "$([ "${n:-0}" -gt 0 ] && echo yes || echo "no ($n)")"
  n=$(lq '{app=\"hr-api\", outcome=\"denied\"}');            check "denied audit lines are labelled outcome=denied" yes "$([ "${n:-0}" -gt 0 ] && echo yes || echo "no ($n)")"
fi

kubectl -n monitoring delete pod netpol-probe prom-probe --wait=false >/dev/null
kubectl -n development delete pod netpol-probe --wait=false >/dev/null
echo "== result: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
