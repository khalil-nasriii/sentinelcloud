#!/usr/bin/env bash
# Kubernetes identities for the lab personas, in ~/.sentinelcloud/personas/ (outside Git, mode 0600).
#
# Since M5 people log in to the API with Keycloak (OIDC, kubelogin): <user>.oidc.kubeconfig.
#   kubectl opens the Keycloak login page (password, plus TOTP for analysts and admins); the API server
#   checks the ID token itself and maps the Keycloak group to the RBAC group: developers -> sentinel:developers.
#   Access is taken away by disabling the user in Keycloak; tokens live 5 minutes.
#
# One client certificate remains: BREAKGLASS-admin.pat (sentinel:platform-admins), for when Keycloak is down.
# Kubernetes cannot revoke a certificate, so it expires after PERSONA_DAYS (default 7) and its file name says
# what it is.
set -euo pipefail
cd "$(dirname "$0")/.."
OUT=${PERSONA_DIR:-$HOME/.sentinelcloud/personas}
DAYS=${PERSONA_DAYS:-7}
ISSUER=${OIDC_ISSUER:-https://localhost:8443/realms/sentinel}
CA_FILE="$HOME/.sentinelcloud/sentinel-root-ca.crt"
KUBELOGIN=$(command -v kubectl-oidc_login || echo "$HOME/.local/bin/kubectl-oidc_login")
[ -x "$KUBELOGIN" ] || { echo "kubelogin missing: run make kubelogin (or make bootstrap)"; exit 1; }
[ -s "$CA_FILE" ] || { echo "missing $CA_FILE: run make ca"; exit 1; }
mkdir -p "$OUT"; chmod 700 "$OUT"
CTX=$(kubectl config current-context)
SERVER=$(kubectl config view --minify -o jsonpath='{.clusters[0].cluster.server}')
WORK=$(mktemp -d); trap 'rm -rf "$WORK"' EXIT
kubectl config view --raw --minify -o jsonpath='{.clusters[0].cluster.certificate-authority-data}' | base64 -d > "$WORK/ca.crt"
rm -f "$OUT/dev.dana.kubeconfig" "$OUT/analyst.sam.kubeconfig"   # M4 certificate personas, replaced by OIDC

# --- OIDC personas (Keycloak user names) --------------------------------------------------------------
for user in dana.dev sam.analyst pat.admin; do
  KC="$OUT/$user.oidc.kubeconfig"; rm -f "$KC"
  kubectl config --kubeconfig="$KC" set-cluster sentinel --server="$SERVER" --certificate-authority="$WORK/ca.crt" --embed-certs >/dev/null
  kubectl config --kubeconfig="$KC" set-credentials "oidc-$user" \
    --exec-api-version=client.authentication.k8s.io/v1 --exec-interactive-mode=IfAvailable \
    --exec-command="$KUBELOGIN" \
    --exec-arg=get-token \
    --exec-arg="--oidc-issuer-url=$ISSUER" \
    --exec-arg=--oidc-client-id=kubernetes \
    --exec-arg=--oidc-pkce-method=S256 \
    --exec-arg="--certificate-authority=$CA_FILE" \
    --exec-arg="--token-cache-dir=$HOME/.kube/cache/oidc-login/$user" \
    --exec-arg="--oidc-auth-request-extra-params=login_hint=$user" >/dev/null
  kubectl config --kubeconfig="$KC" set-context "$user@sentinel" --cluster=sentinel --user="oidc-$user" >/dev/null
  kubectl config --kubeconfig="$KC" use-context "$user@sentinel" >/dev/null
  chmod 600 "$KC"
  printf '%-14s %-30s %s\n' "$user" "OIDC (Keycloak, kubelogin)" "$KC"
done

# --- break-glass certificate ------------------------------------------------------------------------
user=admin.pat; group=sentinel:platform-admins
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
kubectl delete csr "sentinel-$user" >/dev/null
KC="$OUT/BREAKGLASS-$user.kubeconfig"; rm -f "$KC"
kubectl config --kubeconfig="$KC" set-cluster sentinel --server="$SERVER" --certificate-authority="$WORK/ca.crt" --embed-certs >/dev/null
kubectl config --kubeconfig="$KC" set-credentials "$user" --client-certificate="$WORK/$user.crt" --client-key="$WORK/$user.key" --embed-certs >/dev/null
kubectl config --kubeconfig="$KC" set-context "$user@sentinel" --cluster=sentinel --user="$user" >/dev/null
kubectl config --kubeconfig="$KC" use-context "$user@sentinel" >/dev/null
chmod 600 "$KC"
printf '%-14s %-30s %s  (expires %s)\n' "$user" "BREAK-GLASS certificate" "$KC" \
  "$(openssl x509 -in "$WORK/$user.crt" -noout -enddate | cut -d= -f2)"
echo "Admin context unchanged: $CTX"
