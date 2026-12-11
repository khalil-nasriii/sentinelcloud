#!/usr/bin/env bash
# Evidence for the worked incident record (incident-response/incidents/INC-2026-12-11-01.md).
# Usage: tests/m9/incident.sh START investigate      queries only (Alertmanager, Loki: Falco + API audit, cluster state)
#        tests/m9/incident.sh START remediate        the Git fix, Argo CD sync, verification
# START = UTC start of the attack simulation (tests/m9/attack-sim.sh prints it).
set -u
cd "$(dirname "$0")/../.."
START=$1; STEP=$2
IMG=$(kubectl -n production get deploy hr-api -o jsonpath='{.spec.template.spec.containers[?(@.name=="api")].image}')
MON=monitoring.svc.cluster.local

probe() {
  cat <<EOF | kubectl apply -f - >/dev/null
apiVersion: v1
kind: Pod
metadata:
  name: ir-probe
  namespace: monitoring
  labels: { app.kubernetes.io/name: ir-probe, app.kubernetes.io/part-of: sentinelcloud-tests }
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
  kubectl -n monitoring wait --for=condition=Ready pod/ir-probe --timeout=120s >/dev/null
}
lq() { kubectl -n monitoring exec ir-probe -- python -c "
import json,sys,urllib.request,urllib.parse,datetime
s=datetime.datetime.strptime('$START','%Y-%m-%dT%H:%M:%SZ').replace(tzinfo=datetime.timezone.utc)
q=urllib.parse.urlencode({'query':sys.argv[1],'start':str(int(s.timestamp()*1e9)),'end':str(int((s.timestamp()+600)*1e9)),'limit':'1000','direction':'forward'})
r=json.load(urllib.request.urlopen('http://loki.$MON:3100/loki/api/v1/query_range?'+q,timeout=20))
print('\n'.join(x[1] for st in r['data']['result'] for x in st['values']))" "$1" 2>/dev/null; }

if [ "$STEP" = investigate ]; then
  probe
  echo "## 1. Detection: Alertmanager, route security (alerts whose activity started after $START)"
  kubectl -n monitoring exec ir-probe -- python -c "
import json,urllib.request
a=json.load(urllib.request.urlopen('http://kps-kube-prometheus-stack-alertmanager.$MON:9093/api/v2/alerts?filter=category%3D%22security%22',timeout=10))
for x in sorted(a, key=lambda x: x['startsAt']):
    print('  ', x['startsAt'][:19]+'Z', x['labels']['alertname'], x['labels'].get('rule_name',''), 'severity='+x['labels']['severity'], 'receivers='+','.join(r['name'] for r in x['receivers']), 'state='+x['status']['state'])" 2>/dev/null

  echo; echo "## 2. What happened in the container: Falco events (Loki), in order"
  echo '   query: {namespace="runtime-security", container="falco", rule=~".+"} |= "sec-lab"'
  lq '{namespace="runtime-security", container="falco", rule=~".+"} |= "sec-lab"' | jq -r '
    "   \(.time[11:23])Z  \(.priority | .[0:8] | . + "         " | .[0:8])  \(.rule)\n" +
    "        node=\(.hostname) pod=\(.output_fields["k8s.pod.name"]) uid=\(.output_fields["user.uid"]) proc=\(.output_fields["proc.name"]) parent=\(.output_fields["proc.pname"])\n" +
    "        cmd=\(.output_fields["proc.cmdline"] // "-") \(if .output_fields["fd.name"] then "fd=" + .output_fields["fd.name"] else "" end)"'

  echo; echo "## 3. Who: Kubernetes API audit log (Loki, job=kube-audit)"
  echo '   query: {job="kube-audit", subresource="exec"} |= "lab-target"   (who opened processes in the pod)'
  lq '{job="kube-audit", subresource="exec"} |= "lab-target"' | jq -r 'select(.objectRef.name // "" | startswith("lab-target")) |
    "   \(.requestReceivedTimestamp[11:23])Z user=\(.user.username) groups=\(.user.groups | join(",")) from=\(.sourceIPs | join(",")) cmd=\(.requestURI | capture("command=(?<c>[^&]*)").c // "?" | gsub("%2F";"/") | gsub("%20";" "))"' | sort -u
  echo '   query: {job="kube-audit"} |= "system:serviceaccount:sec-lab:lab-target"   (what the stolen token did)'
  lq '{job="kube-audit"} |= "system:serviceaccount:sec-lab:lab-target"' | jq -r '
    "   \(.requestReceivedTimestamp[11:23])Z user=\(.user.username) \(.verb) \(.requestURI) -> \(.responseStatus.code) from=\(.sourceIPs | join(","))"'
  echo '   query: {job="kube-audit"} |= "\"username\":\"admin.pat\""   (everything else admin.pat did in the window)'
  lq '{job="kube-audit"} |= "\"username\":\"admin.pat\""' | jq -r 'select(.objectRef.name // "" | startswith("lab-target") | not) |
    "   \(.requestReceivedTimestamp[11:23])Z \(.verb) \(.requestURI | split("?")[0]) -> \(.responseStatus.code)"' | sort -u | head -10
  echo "   (nothing listed = no other audited action by admin.pat in the 10 minutes after $START)"

  echo; echo "## 4. Blast radius: what the workload and its identity can reach"
  pod=$(kubectl -n sec-lab get pods -l app.kubernetes.io/name=lab-target -o jsonpath='{.items[0].metadata.name}')
  echo "   pod $pod: automountServiceAccountToken(SA)=$(kubectl -n sec-lab get sa lab-target -o jsonpath='{.automountServiceAccountToken}') runAsUser=$(kubectl -n sec-lab get pod $pod -o jsonpath='{.spec.securityContext.runAsUser}') readOnlyRootFilesystem=$(kubectl -n sec-lab get pod $pod -o jsonpath='{.spec.containers[0].securityContext.readOnlyRootFilesystem}')"
  echo "   RBAC of system:serviceaccount:sec-lab:lab-target in sec-lab (beyond discovery):"
  kubectl auth can-i --list -n sec-lab --as=system:serviceaccount:sec-lab:lab-target 2>/dev/null | grep -v -E 'selfsubject|^\s*\[/|nonResource' | sed 's/^/     /'
  for ns in production development security; do
    echo "   can list secrets in $ns: $(kubectl auth can-i list secrets -n $ns --as=system:serviceaccount:sec-lab:lab-target)"
  done
  echo "   NetworkPolicies in sec-lab:"; kubectl -n sec-lab get netpol --no-headers | sed 's/^/     /'
  echo "   Argo CD: $(kubectl -n gitops get application sec-lab -o jsonpath='{.status.sync.status}/{.status.health.status} at {.status.sync.revision}')"
  kubectl -n monitoring delete pod ir-probe --wait=false >/dev/null
fi

if [ "$STEP" = remediate ]; then
  f=gitops/lab/sec-lab/lab-target.yaml
  echo "## 5. Remediation through Git ($(date -u +%FT%TZ))"
  python3 -I - "$f" <<'EOF'
import sys, pathlib
p = pathlib.Path(sys.argv[1]); t = p.read_text()
t = t.replace("automountServiceAccountToken: true   # mistake 1",
              "automountServiceAccountToken: false  # INC-2026-12-11-01: was true; the tool never calls the API")
t = t.replace("      serviceAccountName: lab-target\n",
              "      serviceAccountName: lab-target\n      automountServiceAccountToken: false   # INC-2026-12-11-01 (also forces a new pod)\n")
head, sep, _ = t.partition("---\n# mistake 2:")
assert sep, "NetworkPolicy block not found"
t = head.rstrip() + "\n# INC-2026-12-11-01: the NetworkPolicy allow-api-egress (mistake 2) was removed; Argo CD prunes it.\n"
t = t.replace("# with two deliberate configuration mistakes that the\n# incident INC-2026-12-11-01 finds and fixes through Git (incident-response/incidents/):\n#   1. the ServiceAccount token is mounted although the tool never calls the Kubernetes API;\n#   2. a NetworkPolicy lets it reach the API server.",
              "# Two configuration mistakes were found and fixed through Git by INC-2026-12-11-01\n# (incident-response/incidents/): a mounted ServiceAccount token the tool never needs, and a NetworkPolicy\n# that let it reach the API server.")
p.write_text(t)
EOF
  git --no-pager diff --stat -- "$f"; git --no-pager diff -- "$f" | sed 's/^/   /'
  git add "$f"
  gitleaks git --pre-commit --staged --redact --no-banner --exit-code 1 . >/dev/null 2>&1 || { echo "gitleaks refused"; exit 1; }
  git commit -q -F - <<'EOF'
fix(sec-lab): INC-2026-12-11-01 - no ServiceAccount token, no API egress for lab-target

The workload never calls the Kubernetes API. During the incident its mounted token reached the API
(403 on secrets: the ServiceAccount has no rights, which limited the damage). Remove the token mount
(ServiceAccount and pod) and the NetworkPolicy that allowed API egress. The new pod also ends any
process the intruder left running.

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>
EOF
  echo "   commit $(git rev-parse --short HEAD): $(git log -1 --format=%s)"
  t0=$SECONDS
  make --no-print-directory gitops-push >/dev/null 2>&1 && echo "   pushed to Argo CD's source"
  rev=$(git rev-parse HEAD)
  for _ in $(seq 1 60); do
    s=$(kubectl -n gitops get application sec-lab -o jsonpath='{.status.sync.revision} {.status.sync.status} {.status.health.status}')
    [ "$s" = "$rev Synced Healthy" ] && break; sleep 2
  done
  echo "   Argo CD: $s  (+$((SECONDS-t0)) s from push)"
fi

if [ "$STEP" = remediate ] || [ "$STEP" = verify ]; then
  # Wait for the new pod itself: "Synced" only means the Deployment object matches Git (the first run of this
  # script checked the old pod, which was still running; see the evidence file).
  for _ in $(seq 1 60); do
    n=$(kubectl -n sec-lab get pods -l app.kubernetes.io/name=lab-target -o json |
        jq '[.items[] | select(.spec.automountServiceAccountToken == false and .status.phase == "Running" and .metadata.deletionTimestamp == null)] | length')
    old=$(kubectl -n sec-lab get pods -l app.kubernetes.io/name=lab-target -o json | jq '[.items[] | select(.spec.automountServiceAccountToken != false)] | length')
    [ "$n" -ge 1 ] && [ "$old" -eq 0 ] && break; sleep 2
  done
  echo; echo "## 6. Verification ($(date -u +%FT%TZ))"
  pod=$(kubectl -n sec-lab get pods -l app.kubernetes.io/name=lab-target -o json | jq -r '[.items[] | select(.spec.automountServiceAccountToken == false and .status.phase == "Running")][0].metadata.name')
  echo "   pod now: $pod, pods in sec-lab: $(kubectl -n sec-lab get pods --no-headers | wc -l), pods with a token mount: $old"
  echo "   NetworkPolicies now: $(kubectl -n sec-lab get netpol -o name | xargs)"
  echo "   token in the pod: $(kubectl -n sec-lab exec $pod -c app -- sh -c 'ls /var/run/secrets/kubernetes.io/serviceaccount 2>&1 || true' | head -1)"
  echo "   TCP to the API (10.43.0.1:443) from the pod: $(kubectl -n sec-lab exec $pod -c app -- python -c "
import socket; s=socket.socket(); s.settimeout(4)
try: s.connect(('10.43.0.1',443)); print('OPEN')
except Exception: print('BLOCKED')")"
  echo "   attack step 4 again:"
  kubectl -n sec-lab exec $pod -c app -- python -c '
try: open("/var/run/secrets/kubernetes.io/serviceaccount/token").read(); print("     token readable")
except OSError as e: print("     no token mounted:", e.strerror)'
fi
