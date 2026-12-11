#!/usr/bin/env bash
# M9 live tests: the Kyverno exception boundary, Falco's deployment, detections end to end (Falco -> Loki,
# Falco -> Prometheus -> Alertmanager), and the API audit log in Loki.
# Usage: tests/m9/runtime.sh [START]   START = UTC time of the attack simulation to check (default: run
# tests/m9/attack-sim.sh now). Probe pods reuse the deployed hr-api image.
set -u
cd "$(dirname "$0")/../.."
IMG=$(kubectl -n production get deploy hr-api -o jsonpath='{.spec.template.spec.containers[?(@.name=="api")].image}')
NS=runtime-security
MON=monitoring.svc.cluster.local
pass=0; fail=0
check() { if [ "$2" = "$3" ]; then echo "PASS  $1 ($3)"; pass=$((pass+1)); else echo "FAIL  $1 (expected $2, got $3)"; fail=$((fail+1)); fi; }
yesno() { if eval "$1"; then echo yes; else echo no; fi; }

echo "== Kyverno: one exception, in namespace kyverno only, with compensating controls"
args=$(kubectl -n kyverno get deploy kyverno-admission-controller -o json | jq -r '.spec.template.spec.containers[0].args[]')
check "PolicyExceptions enabled"                     yes "$(yesno 'grep -qx -- --enablePolicyException=true <<<"$args"')"
check "exceptions honoured only in namespace kyverno" yes "$(yesno 'grep -qx -- --exceptionNamespace=kyverno <<<"$args"')"
check "exceptions in the cluster"                    "kyverno/runtime-security-agents" \
  "$(kubectl get policyexceptions.policies.kyverno.io -A -o jsonpath='{range .items[*]}{.metadata.namespace}/{.metadata.name}{" "}{end}' | xargs)"
check "developers cannot write exceptions"           no "$(kubectl auth can-i create policyexceptions.policies.kyverno.io -n kyverno --as=dev --as-group=sentinel:developers)"
check "analysts cannot write exceptions"             no "$(kubectl auth can-i create policyexceptions.policies.kyverno.io -n kyverno --as=ana --as-group=sentinel:security-analysts)"

# Server-side dry runs in runtime-security (PSA privileged there, so Kyverno is the only gate being tested).
try_pod() { # name sa extra-spec-json container-securityContext-json mount-readonly
  local spec
  spec=$(jq -n --arg n "$1" --arg sa "$2" --arg img "$IMG" --argjson extra "$3" --argjson sc "$4" --argjson ro "$5" '{
    apiVersion: "v1", kind: "Pod", metadata: {name: $n, namespace: "runtime-security"},
    spec: ({serviceAccountName: $sa, automountServiceAccountToken: false,
      containers: [{name: "c", image: $img, command: ["sleep", "1"], securityContext: $sc,
                    resources: {requests: {cpu: "10m", memory: "16Mi"}, limits: {cpu: "50m", memory: "32Mi"}},
                    volumeMounts: [{name: "proc", mountPath: "/host/proc", readOnly: $ro}]}],
      volumes: [{name: "proc", hostPath: {path: "/proc"}}]} + $extra)}')
  if out=$(kubectl apply --dry-run=server -f - <<<"$spec" 2>&1); then echo admitted; else
    grep -q 'disallow-privileged-and-host\|runtime-security agents\|hostPath\|capabilities' <<<"$out" && echo refused || echo "error: ${out:0:120}"; fi
}
check "SA falco, read-only hostPath, cap BPF -> admitted"   admitted "$(try_pod t1 falco '{}' '{"capabilities":{"add":["BPF"],"drop":["ALL"]}}' true)"
check "SA default, same pod -> refused (not the agents)"    refused  "$(try_pod t2 default '{}' '{"capabilities":{"add":["BPF"],"drop":["ALL"]}}' true)"
check "SA falco, writable hostPath -> refused"              refused  "$(try_pod t3 falco '{}' '{}' false)"
check "SA falco, privileged -> refused"                     refused  "$(try_pod t4 falco '{}' '{"privileged":true}' true)"
check "SA falco, hostPID -> refused"                        refused  "$(try_pod t5 falco '{"hostPID":true}' '{}' true)"
check "SA falco, cap NET_ADMIN -> refused"                  refused  "$(try_pod t6 falco '{}' '{"capabilities":{"add":["NET_ADMIN"]}}' true)"
check "SA falco in namespace security -> refused (PSA or Kyverno)" yes "$(yesno '! kubectl -n security run t7 --image="$IMG" --dry-run=server --overrides="{\"spec\":{\"serviceAccountName\":\"default\",\"volumes\":[{\"name\":\"p\",\"hostPath\":{\"path\":\"/proc\"}}]}}" >/dev/null 2>&1')"

echo "== Falco: one instance per node, modern eBPF, least privilege"
pods=$(kubectl -n $NS get pods -l app.kubernetes.io/name=falco -o json)
check "Falco pods ready"           3 "$(jq '[.items[] | select(all(.status.containerStatuses[]; .ready))] | length' <<<"$pods")"
check "one per node"               3 "$(jq '[.items[].spec.nodeName] | unique | length' <<<"$pods")"
check "no privileged container"    0 "$(jq '[.items[].spec.containers[] | select(.securityContext.privileged == true)] | length' <<<"$pods")"
check "no hostPID / hostNetwork"   0 "$(jq '[.items[] | select(.spec.hostPID == true or .spec.hostNetwork == true)] | length' <<<"$pods")"
check "every /host mount read-only" 0 "$(jq '[.items[].spec.containers[].volumeMounts[] | select((.mountPath | startswith("/host/")) and (.readOnly != true))] | length' <<<"$pods")"
p0=$(jq -r '.items[0].metadata.name' <<<"$pods")
check "engine: modern BPF probe"   yes "$(yesno 'kubectl -n $NS logs $p0 -c falco | grep -q "modern BPF probe"')"
check "audit shipper ready on the server node" "true k3d-sentinel-server-0" \
  "$(kubectl -n $NS get pods -l app.kubernetes.io/name=audit-shipper -o jsonpath='{.items[0].status.containerStatuses[0].ready} {.items[0].spec.nodeName}')"

echo "== attack simulation (tests/m9/attack-sim.sh)"
if [ -n "${1:-}" ]; then START=$1; echo "   using the run that started at $START"
else START=$(tests/m9/attack-sim.sh | tee /dev/stderr | sed -n 's/^start=\([^ ]*\).*/\1/p'); fi
echo "   waiting 60 s (Alloy -> Loki, Prometheus scrape 30 s, rule evaluation)"; sleep 60

cat <<EOF | kubectl apply -f - >/dev/null
apiVersion: v1
kind: Pod
metadata:
  name: m9-probe
  namespace: monitoring
  labels: { app.kubernetes.io/name: m9-probe, app.kubernetes.io/part-of: sentinelcloud-tests }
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
kubectl -n monitoring wait --for=condition=Ready pod/m9-probe --timeout=120s >/dev/null
# Loki: lines matching a LogQL query since START (prints the count; with "lines" prints them).
lq() { kubectl -n monitoring exec m9-probe -- python -c "
import json,sys,urllib.request,urllib.parse,datetime
s=datetime.datetime.strptime('$START','%Y-%m-%dT%H:%M:%SZ').replace(tzinfo=datetime.timezone.utc)
q=urllib.parse.urlencode({'query':sys.argv[1],'start':str(int(s.timestamp()*1e9)),'limit':'1000','direction':'forward'})
r=json.load(urllib.request.urlopen('http://loki.$MON:3100/loki/api/v1/query_range?'+q,timeout=20))
v=[x[1] for st in r['data']['result'] for x in st['values']]
print('\n'.join(v) if len(sys.argv)>2 else len(v))" "$@" 2>/dev/null; }
prom() { kubectl -n monitoring exec m9-probe -- python -c "
import sys,urllib.request,urllib.parse
sys.stdout.write(urllib.request.urlopen('http://kps-kube-prometheus-stack-prometheus.$MON:9090/api/v1/query?'+urllib.parse.urlencode({'query':sys.argv[1]}),timeout=10).read().decode())" "$1" 2>/dev/null; }
am() { kubectl -n monitoring exec m9-probe -- python -c "
import sys,urllib.request
sys.stdout.write(urllib.request.urlopen('http://kps-kube-prometheus-stack-alertmanager.$MON:9093/api/v2/alerts?filter=category%3D%22security%22',timeout=10).read().decode())" 2>/dev/null; }

echo "== detections in Loki (Falco JSON lines for sec-lab since $START)"
sel='{namespace="runtime-security", container="falco"} |= "sec-lab"'
for r in "Terminal shell in container" "Search Private Keys or Passwords" "Contact K8S API Server From Container" "Fileless execution via memfd_create"; do
  n=$(lq "{namespace=\"runtime-security\", container=\"falco\", rule=\"$r\"} |= \"lab-target\"")
  check "detected: $r (exactly once, no duplicate from the other 2 instances)" 1 "${n:-0}"
done
n=$(lq '{namespace="runtime-security", container="falco", rule="Read sensitive file untrusted"} |= "lab-target"')
check "refused read of /etc/shadow raises no 'Read sensitive file' (rule needs a successful open)" 0 "${n:-0}"
check "events carry pod metadata (k8s.pod.name=lab-target-*)" yes \
  "$(yesno 'lq "$sel" lines | jq -e -s "length > 0 and all(.output_fields[\"k8s.pod.name\"] | startswith(\"lab-target\"))" >/dev/null')"
check "events carry the image" yes \
  "$(yesno 'lq "$sel" lines | jq -e -s "length > 0 and all(.output_fields[\"container.image.repository\"] == \"sentinel-registry:5000/hr-api\")" >/dev/null')"

echo "== noise: Falco events outside sec-lab since $START (each one is reviewed in tests/m9/README.md)"
lq '{namespace="runtime-security", container="falco", rule=~".+"} != "sec-lab"' lines | jq -r '"   \(.priority) \(.rule) ns=\(.output_fields["k8s.ns.name"]) pod=\(.output_fields["k8s.pod.name"]) cmd=\(.output_fields["proc.cmdline"] // "-")"' | sort | uniq -c | head -20

n=$(lq '{namespace="runtime-security", container="falco", rule=~"Fileless.*|Search Private.*|Terminal shell.*|Contact K8S.*"} |= "\"k8s.ns.name\":null"')
check "no copies of the simulation's events without pod metadata (other nodes' instances)" 0 "${n:-0}"

echo "== metrics and alerts (Prometheus -> Alertmanager, route security)"
check "Prometheus scrapes 3 Falco instances" 3 "$(prom 'count(up{namespace="runtime-security", job="falco-metrics"} == 1)' | jq -r '.data.result[0].value[1] // 0')"
check "runtime.falco rules loaded" 6 "$(prom 'count(ALERTS) or vector(0)' >/dev/null; kubectl -n monitoring exec m9-probe -- python -c "
import urllib.request,json
r=json.load(urllib.request.urlopen('http://kps-kube-prometheus-stack-prometheus.$MON:9090/api/v1/rules',timeout=10))
print(sum(len(g['rules']) for g in r['data']['groups'] if g['name']=='runtime.falco'))" 2>/dev/null)"
# Scrape (30 s) + evaluation (30 s) + Alertmanager group_wait (10 s): poll for up to 3 minutes.
for _ in $(seq 1 18); do
  alerts=$(am)
  [ "$(jq '[.[] | select(.labels.alertname | startswith("Falco"))] | length' <<<"${alerts:-[]}")" -ge 4 ] && break
  sleep 10
done
for a in FalcoCriticalEvent FalcoShellInContainer FalcoSecurityEvent FalcoApiContactFromWorkload; do
  check "Alertmanager has $a (receiver security)" yes "$(yesno 'jq -e --arg a "$a" "any(.[]; .labels.alertname == \$a and any(.receivers[]; .name == \"security\"))" <<<"$alerts" >/dev/null')"
done
check "FalcoDown not firing" no "$(yesno 'jq -e "any(.[]; .labels.alertname == \"FalcoDown\")" <<<"$alerts" >/dev/null')"

echo "== Kubernetes API audit log in Loki (job=kube-audit)"
execs() { lq '{job="kube-audit", subresource="exec"} |= "lab-target"' lines | jq -c 'select(.objectRef.name // "" | startswith("lab-target"))'; }
check "exec into lab-target recorded with the user" yes \
  "$(yesno 'execs | jq -e -s "length > 0 and all(.user.username | length > 0)" >/dev/null')"
# Before the INC-2026-12-11-01 fix the target had a token and an API route: its request must be recorded (403).
# After the fix it has neither: no request from it may reach the API at all.
tokq='lq "{job=\"kube-audit\", resource=\"secrets\"} |= \"system:serviceaccount:sec-lab:lab-target\"" lines'
if [ "$(kubectl -n sec-lab get deploy lab-target -o jsonpath='{.spec.template.spec.automountServiceAccountToken}')" = false ]; then
  check "remediated target: no API request from its ServiceAccount" 0 "$(eval "$tokq" | grep -c .)"
else
  check "the stolen token's 403 on secrets recorded" yes "$(yesno "$tokq"' | jq -e -s "any(.responseStatus.code == 403)" >/dev/null')"
fi
echo "   who opened shells in lab-target:"
execs | jq -r '"   \(.requestReceivedTimestamp) \(.user.username) groups=\(.user.groups | join(",")) \(.requestURI | split("?")[0])"' | sort -u | head -10

kubectl -n monitoring delete pod m9-probe --wait=false >/dev/null
echo "== result: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
