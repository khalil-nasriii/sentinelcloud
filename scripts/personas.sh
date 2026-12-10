#!/usr/bin/env bash
# Lab identities for the M4 RBAC personas. Each persona gets a client certificate signed by the cluster
# (CertificateSigningRequest, signer kubernetes.io/kube-apiserver-client) and a kubeconfig in
# ~/.sentinelcloud/personas/ (outside Git, mode 0600).
#
# Why short-lived certificates: Kubernetes cannot revoke a client certificate. Expiry is the only way to
# take access back, so these expire after PERSONA_DAYS (default 7). In M5, Keycloak OIDC replaces them;
# the group names stay the same, so the RBAC bindings do not change.
set -euo pipefail
OUT=${PERSONA_DIR:-$HOME/.sentinelcloud/personas}
DAYS=${PERSONA_DAYS:-7}
declare -A GROUP=(
  [dev.dana]=sentinel:developers
  [analyst.sam]=sentinel:security-analysts
  [admin.pat]=sentinel:platform-admins   # break-glass; its kubeconfig file name says so
)
mkdir -p "$OUT"; chmod 700 "$OUT"
CTX=$(kubectl config current-context)
SERVER=$(kubectl config view --minify -o jsonpath='{.clusters[0].cluster.server}')
WORK=$(mktemp -d); trap 'rm -rf "$WORK"' EXIT
kubectl config view --raw --minify -o jsonpath='{.clusters[0].cluster.certificate-authority-data}' | base64 -d > "$WORK/ca.crt"

for user in "${!GROUP[@]}"; do
  group=${GROUP[$user]}
  name=$user; [ "$group" = sentinel:platform-admins ] && name="BREAKGLASS-$user"
  openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-256 -out "$WORK/$user.key" 2>/dev/null
  openssl req -new -key "$WORK/$user.key" -subj "/CN=$user/O=$group" -out "$WORK/$user.csr"
  kubectl delete csr "sentinel-$user" --ignore-not-found >/dev/null
  cat <<CSR | kubectl apply -f - >/dev/null
apiVersion: certificates.k8s.io/v1
kind: CertificateSigningRequest
metadata:
  name: sentinel-$user
spec:
  request: $(base64 -w0 < "$WORK/$user.csr")
  signerName: kubernetes.io/kube-apiserver-client
  expirationSeconds: $((DAYS * 86400))
  usages: [client auth]
CSR
  kubectl certificate approve "sentinel-$user" >/dev/null
  for _ in $(seq 1 30); do
    cert=$(kubectl get csr "sentinel-$user" -o jsonpath='{.status.certificate}'); [ -n "$cert" ] && break; sleep 1
  done
  [ -n "$cert" ] || { echo "CSR for $user was not signed"; exit 1; }
  echo "$cert" | base64 -d > "$WORK/$user.crt"
  kubectl delete csr "sentinel-$user" >/dev/null     # the certificate is issued; nothing to keep in the cluster
  KC="$OUT/$name.kubeconfig"; rm -f "$KC"
  kubectl config --kubeconfig="$KC" set-cluster sentinel --server="$SERVER" --certificate-authority="$WORK/ca.crt" --embed-certs >/dev/null
  kubectl config --kubeconfig="$KC" set-credentials "$user" --client-certificate="$WORK/$user.crt" --client-key="$WORK/$user.key" --embed-certs >/dev/null
  kubectl config --kubeconfig="$KC" set-context "$user@sentinel" --cluster=sentinel --user="$user" >/dev/null
  kubectl config --kubeconfig="$KC" use-context "$user@sentinel" >/dev/null
  chmod 600 "$KC"
  printf '%-14s %-28s %s  (expires %s)\n' "$user" "$group" "$KC" \
    "$(openssl x509 -in "$WORK/$user.crt" -noout -enddate | cut -d= -f2)"
done
echo "Admin context unchanged: $CTX"
