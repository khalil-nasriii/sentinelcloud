#!/usr/bin/env bash
# M7 tests: the Git mirror is read-only and append-only, NetworkPolicies, Argo CD's RBAC boundary,
# project boundary, UI/API over HTTPS, and the HR apps synced from the commit that is checked out.
# Probe pods reuse the deployed hr-api image (policy-compliant). Nothing here prints a secret.
set -u
cd "$(dirname "$0")/../.."
IMG=$(kubectl -n production get deploy hr-api -o jsonpath='{.spec.template.spec.containers[?(@.name=="api")].image}')
CA="$HOME/.sentinelcloud/sentinel-root-ca.crt"
MIRROR=git://git-mirror.gitops.svc.cluster.local/sentinelcloud.git
EXT="ext::kubectl -n gitops exec -i deploy/git-mirror -c git -- %S /srv/git/sentinelcloud.git"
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
tcp() { # ns pod host port -> OPEN | BLOCKED | NO-DNS
  kubectl -n "$1" exec "$2" -- python -c "
import socket,sys
try: ip=socket.gethostbyname('$3')
except Exception: print('NO-DNS'); sys.exit()
s=socket.socket(); s.settimeout(4)
try: s.connect((ip,$4)); print('OPEN')
except Exception: print('BLOCKED')" 2>/dev/null
}
# The repo-server image has bash and git but no python.
rs_tcp() { kubectl -n gitops exec deploy/argocd-repo-server -c repo-server -- bash -c "timeout 5 bash -c '</dev/tcp/$1/$2' 2>/dev/null && echo OPEN || echo BLOCKED" 2>/dev/null; }

echo "== setup: probe pods in development and gitops (image $IMG)"
probe_pod development netpol-probe; probe_pod gitops netpol-probe
kubectl -n development wait --for=condition=Ready pod/netpol-probe --timeout=120s >/dev/null
kubectl -n gitops wait --for=condition=Ready pod/netpol-probe --timeout=120s >/dev/null
GITOPS=gitops.svc.cluster.local

echo "== Git mirror: holds exactly the local main, read-only over git://, append-only via kubectl exec"
head=$(git rev-parse main)
mirror_head=$(git -c protocol.ext.allow=always ls-remote "$EXT" refs/heads/main 2>/dev/null | cut -f1)
check "mirror main == local main"                   "$head" "$mirror_head"
# Argo CD's source: the mirror until 2026-12-11, then GitHub (the mirror is kept in step as a fallback).
SRC=$(yq '.configs.repositories.sentinelcloud.url' gitops/argocd/values.yaml)
GH=no; case "$SRC" in https://github.com/*) GH=yes;; esac
echo "   Argo CD source: $SRC"
check "every Application uses that source"          0 "$(grep -rh 'repoURL:' gitops/apps gitops/bootstrap | grep -vcF "$SRC")"
rs_head=$(kubectl -n gitops exec deploy/argocd-repo-server -c repo-server -- git ls-remote "$SRC" refs/heads/main 2>/dev/null | cut -f1)
check "repo-server reads its source ($([ $GH = yes ] && echo GitHub over HTTPS || echo mirror over git://))" "$head" "$rs_head"
out=$(kubectl -n gitops exec deploy/argocd-repo-server -c repo-server -- bash -c "
  cd \$(mktemp -d) && git init -q && git -c user.name=t -c user.email=t@t commit -q --allow-empty -m x &&
  git push $MIRROR HEAD:refs/heads/evil 2>&1" 2>&1)
check "anonymous push over git:// refused"          refused "$(grep -qiE 'not enabled|denied|access|rejected|fatal' <<<"$out" && echo refused || echo "ACCEPTED: $out")"
out=$(git -c protocol.ext.allow=always push --force "$EXT" main~1:refs/heads/main 2>&1)
check "history rewrite (force push) refused"        refused "$(grep -q 'non-fast-forward' <<<"$out" && echo refused || echo "$out" | tail -1)"
out=$(git -c protocol.ext.allow=always push "$EXT" :refs/heads/main 2>&1)
check "branch deletion refused"                     refused "$(grep -qi 'deletion prohibited\|refusing to delete\|deny deleting' <<<"$out" && echo refused || echo "$out" | tail -1)"
for who in "sentinel:developers" "sentinel:security-analysts"; do
  check "$who cannot push (no pods/exec in gitops)" no "$(kubectl auth can-i create pods --subresource=exec -n gitops --as=probe --as-group=$who 2>/dev/null)"
done
check "sentinel:platform-admins can push"           yes "$(kubectl auth can-i create pods --subresource=exec -n gitops --as=probe --as-group=sentinel:platform-admins 2>/dev/null)"

echo "== NetworkPolicies"
check "dev pod -> git mirror :9418"                 BLOCKED "$(tcp development netpol-probe git-mirror.$GITOPS 9418)"
check "gitops pod (not repo-server) -> git mirror"  BLOCKED "$(tcp gitops netpol-probe git-mirror.$GITOPS 9418)"
check "dev pod -> argocd-server :8080 (only via Traefik)" BLOCKED "$(tcp development netpol-probe argocd-server.$GITOPS 80)"
check "dev pod -> argocd-repo-server :8081"         BLOCKED "$(tcp development netpol-probe argocd-repo-server.$GITOPS 8081)"
check "gitops probe -> Kubernetes API"              BLOCKED "$(tcp gitops netpol-probe kubernetes.default.svc.cluster.local 443)"
check "repo-server -> git mirror :9418"             OPEN    "$(rs_tcp git-mirror.$GITOPS 9418)"
if [ $GH = yes ]; then
  check "repo-server -> internet :443 (GitHub source)"   OPEN    "$(rs_tcp 1.1.1.1 443)"
  check "repo-server -> internet :80 (HTTPS only)"       BLOCKED "$(rs_tcp 1.1.1.1 80)"
  check "repo-server -> private range 10.42.0.1:443"     BLOCKED "$(rs_tcp 10.42.0.1 443)"
else
  check "repo-server -> internet 1.1.1.1:443 (no GitHub yet)" BLOCKED "$(rs_tcp 1.1.1.1 443)"
fi
check "repo-server -> Kubernetes API (renders only)" BLOCKED "$(rs_tcp 10.43.0.1 443)"

echo "== Argo CD's Kubernetes rights: the two app namespaces, nothing else"
SA=system:serviceaccount:gitops:argocd-application-controller
can() { kubectl auth can-i "$@" --as=$SA 2>/dev/null; }
check "controller: update deployments in production"    yes "$(can update deployments -n production)"
check "controller: update deployments in development"   yes "$(can update deployments -n development)"
check "controller: anything in security (Vault)"        no  "$(can get secrets -n security)"
check "controller: anything in identity (Keycloak)"     no  "$(can get secrets -n identity)"
check "controller: anything in kube-system"             no  "$(can create pods -n kube-system)"
check "controller: create namespaces"                   no  "$(can create namespaces)"
check "controller: create clusterrolebindings"          no  "$(can create clusterrolebindings)"
check "controller: list nodes"                          no  "$(can list nodes)"
check "argocd-server: delete in production (read-only)" no  "$(kubectl auth can-i delete deployments -n production --as=system:serviceaccount:gitops:argocd-server 2>/dev/null)"
check "no ClusterRoleBinding for any argocd SA"         0   "$(kubectl get clusterrolebindings -o json | jq '[.items[] | select(.subjects[]? | .namespace=="gitops")] | length')"

echo "== Argo CD project boundary: an Application aimed at namespace security is refused"
cat <<EOF | kubectl apply -f - >/dev/null
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata: { name: m7-boundary-test, namespace: gitops }
spec:
  project: sentinel-apps
  source: { repoURL: $(yq '.spec.source.repoURL' gitops/apps/hr-api-dev.yaml), targetRevision: main, path: applications/hr-api/chart }
  destination: { server: https://kubernetes.default.svc, namespace: security }
EOF
for _ in $(seq 1 20); do
  cond=$(kubectl -n gitops get applications.argoproj.io m7-boundary-test -o jsonpath='{.status.conditions[*].type}' 2>/dev/null)
  [ -n "$cond" ] && break; sleep 3
done
msg=$(kubectl -n gitops get applications.argoproj.io m7-boundary-test -o jsonpath='{.status.conditions[*].message}' 2>/dev/null)
check "destination security not permitted by project" InvalidSpecError "$cond"
echo "      message: ${msg:0:160}"
kubectl -n gitops delete applications.argoproj.io m7-boundary-test --wait=false >/dev/null
check "default project locked (no destinations)"  0 "$(kubectl -n gitops get appprojects.argoproj.io default -o json | jq '.spec.destinations // [] | length')"

echo "== Argo CD over HTTPS through Traefik (lab CA)"
code() { curl -s -o /dev/null -w '%{http_code}' --cacert "$CA" --resolve "argocd.localhost:8443:127.0.0.1" "https://argocd.localhost:8443$1" "${@:2}"; }
check "GET /healthz"                                200 "$(code /healthz)"
check "GET /api/v1/applications without login"      401 "$(code /api/v1/applications)"
# Login with the break-glass account: the password goes from the 0600 file to curl's stdin, never to argv.
token=$(set -a; . "$HOME/.sentinelcloud/argocd/admin.env"; jq -n '{username: env.ARGOCD_USER, password: env.ARGOCD_PASSWORD}' |
  curl -s --cacert "$CA" --resolve argocd.localhost:8443:127.0.0.1 -H 'Content-Type: application/json' -d @- https://argocd.localhost:8443/api/v1/session | jq -r '.token // empty')
check "admin login returns a session token"         yes "$([ -n "$token" ] && echo yes || echo no)"
apps=$(curl -s --cacert "$CA" --resolve argocd.localhost:8443:127.0.0.1 -H @<(printf 'Authorization: Bearer %s' "$token") https://argocd.localhost:8443/api/v1/applications | jq -r '[.items[].metadata.name] | sort | join(",")')
check "API lists the Applications (sec-lab since M9)" "hr-api-dev,hr-api-prod,sec-lab,sentinel-root" "$apps"
unset token

echo "== Applications: synced from the checked-out commit, healthy"
for app in sentinel-root hr-api-dev hr-api-prod; do
  st=$(kubectl -n gitops get applications.argoproj.io "$app" -o jsonpath='{.status.sync.status}/{.status.health.status}/{.status.sync.revision}')
  check "$app Synced/Healthy at main" "Synced/Healthy/$head" "$st"
done
for ns in development production; do
  env=$([ $ns = production ] && echo prod || echo dev)
  want=$(yq '.image.tag' applications/hr-api/chart/values-$env.yaml)
  got=$(kubectl -n $ns get deploy hr-api -o jsonpath='{.spec.template.spec.containers[?(@.name=="api")].image}'); got=${got##*:}
  check "$ns runs the tag from values-$env.yaml" "$want" "$got"
  check "$ns deployment tracked by Argo CD" "hr-api-$env" "$(kubectl -n $ns get deploy hr-api -o jsonpath='{.metadata.annotations.argocd\.argoproj\.io/tracking-id}' | cut -d: -f1)"
done
check "database never pruned/deleted by Argo CD" "Prune=false,Delete=false" "$(kubectl -n production get clusters.postgresql.cnpg.io hr-db -o jsonpath='{.metadata.annotations.argocd\.argoproj\.io/sync-options}')"

kubectl -n development delete pod netpol-probe --wait=false >/dev/null
kubectl -n gitops delete pod netpol-probe --wait=false >/dev/null
echo "== result: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
