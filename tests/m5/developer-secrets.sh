#!/usr/bin/env bash
# M5 closes the M4 gap "developers can read Secrets in development". Every path is tried as dev.dana
# (M4 client-certificate persona, group sentinel:developers). Server-side dry runs: nothing is created.
set -u
cd "$(dirname "$0")/../.."
DEV=${DEV_KUBECONFIG:-$HOME/.sentinelcloud/personas/dev.dana.kubeconfig}   # since the rebuild: an OIDC token kubeconfig
[ -f "$DEV" ] || { echo "missing $DEV: run with DEV_KUBECONFIG=<file from tests/m5/oidc-token-config.sh dana.dev <file>>"; exit 1; }
k() { kubectl --kubeconfig "$DEV" -n development "$@"; }
pass=0; fail=0
check() { if [ "$2" = "$3" ]; then printf 'PASS  %-60s %s\n' "$1" "$3"; pass=$((pass+1)); else printf 'FAIL  %-60s expected %s, got %s\n' "$1" "$2" "$3"; fail=$((fail+1)); fi; }
IMG=$(kubectl -n development get deploy hr-api -o jsonpath='{.spec.template.spec.containers[0].image}')
pod() { # name extra-volume-yaml extra-env-yaml
cat <<YAML
apiVersion: v1
kind: Pod
metadata:
  name: $1
  labels: { app.kubernetes.io/name: dev-debug, app.kubernetes.io/part-of: sentinelcloud }
spec:
  automountServiceAccountToken: false
  securityContext: { runAsNonRoot: true, runAsUser: 10001, seccompProfile: { type: RuntimeDefault } }
  containers:
    - name: c
      image: $IMG
      command: ["sleep", "60"]
      securityContext: { allowPrivilegeEscalation: false, readOnlyRootFilesystem: true, capabilities: { drop: [ALL] } }
      resources: { requests: { cpu: 10m, memory: 32Mi }, limits: { memory: 64Mi } }
$3
$2
YAML
}
try() { k create --dry-run=server -f - 2>&1 | head -1; }

echo "== RBAC"
check "dev.dana: get secrets (development)"        no "$(k auth can-i get secrets)"
check "dev.dana: list secrets (development)"       no "$(k auth can-i list secrets)"
# --subresource: "pods/exec" alone is read by kubectl as a pod named exec (a false "yes")
check "dev.dana: create pods/exec (development)"   no "$(k auth can-i create pods --subresource=exec)"
check "dev.dana: create pods/portforward"          no "$(k auth can-i create pods --subresource=portforward)"
P=$(kubectl -n development get pod -l app.kubernetes.io/name=hr-api -o name | head -1)
r=$(k exec "$P" -c api -- id 2>&1 | head -1); echo "   $r"
check "real kubectl exec into the dev hr-api pod -> forbidden" yes "$(grep -qi forbidden <<<"$r" && echo yes || echo no)"
check "dev.dana: create deployments (still works)" yes "$(k auth can-i create deployments)"
r=$(k get secret hr-db-app -o name 2>&1); echo "   $r"
check "kubectl get secret hr-db-app -> Forbidden" yes "$(grep -q Forbidden <<<"$r" && echo yes || echo no)"

echo "== Kyverno restrict-secret-references (the pod-mount path RBAC cannot close)"
r=$(pod sneak-vol "  volumes: [{ name: s, secret: { secretName: hr-db-app } }]" "      volumeMounts: [{ name: s, mountPath: /s }]" | try); echo "   $r"
check "pod mounting Secret hr-db-app -> denied by Kyverno" yes "$(grep -q 'restrict-secret-references' <<<"$r" && echo yes || echo no)"
r=$(pod sneak-env "" "      env: [{ name: PW, valueFrom: { secretKeyRef: { name: hr-db-app, key: password } } }]" | try); echo "   $r"
check "pod with env from Secret -> denied by Kyverno" yes "$(grep -q 'restrict-secret-references' <<<"$r" && echo yes || echo no)"
r=$(pod sneak-proj "  volumes: [{ name: s, projected: { sources: [{ secret: { name: hr-db-app } }] } }]" "      volumeMounts: [{ name: s, mountPath: /s }]" | try); echo "   $r"
check "pod with projected Secret -> denied by Kyverno" yes "$(grep -q 'restrict-secret-references' <<<"$r" && echo yes || echo no)"
r=$(pod sneak-vol "  volumes: [{ name: s, secret: { secretName: hr-db-app } }]" "      volumeMounts: [{ name: s, mountPath: /s }]" \
  | yq '{"apiVersion":"apps/v1","kind":"Deployment","metadata":{"name":"sneak-deploy","labels":.metadata.labels},"spec":{"selector":{"matchLabels":{"app.kubernetes.io/name":"dev-debug"}},"template":{"metadata":{"labels":.metadata.labels},"spec":.spec}}}' | try); echo "   $r"
check "Deployment whose template mounts a Secret -> denied (autogen)" yes "$(grep -q 'restrict-secret-references' <<<"$r" && echo yes || echo no)"
r=$(pod ok-ca "  volumes: [{ name: ca, secret: { secretName: vault-ca } }]" "      volumeMounts: [{ name: ca, mountPath: /ca }]" | try); echo "   $r"
check "pod mounting only the public vault-ca -> admitted" yes "$(grep -q 'created (server dry run)' <<<"$r" && echo yes || echo no)"
r=$(pod plain "" "" | try); echo "   $r"
check "pod without Secrets -> admitted" yes "$(grep -q 'created (server dry run)' <<<"$r" && echo yes || echo no)"
r=$(pod admin-mount "  volumes: [{ name: s, secret: { secretName: hr-db-app } }]" "      volumeMounts: [{ name: s, mountPath: /s }]" \
  | kubectl -n development create --dry-run=server -f - 2>&1 | head -1); echo "   (platform admin, same pod) $r"
check "the policy applies to developers only (admin dry run admitted)" yes "$(grep -q 'created (server dry run)' <<<"$r" && echo yes || echo no)"

echo "SUMMARY: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
