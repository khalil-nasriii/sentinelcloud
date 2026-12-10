# Stage 30: identity and secrets services. Keycloak (identity namespace) and Vault (security namespace).
# Their configuration (realm, Vault mounts and policies) is a separate stage (40), because those
# providers need the services running and, for Vault, initialised and unsealed first.

variable "keycloak_image_tag" {
  type        = string
  description = "Tag of sentinel-registry:5000/keycloak built by 'make keycloak-image'"
  default     = "26.8.2-s1"
}

resource "helm_release" "keycloak" {
  name      = "keycloak"
  chart     = "${path.module}/../../platform/keycloak/chart"
  namespace = "identity"
  wait      = true
  timeout   = 900

  values = [yamlencode({
    image = { tag = var.keycloak_image_tag }
  })]
}

# A second door to Traefik's HTTPS port with a FIXED ClusterIP, for the API server's OIDC discovery.
# Traefik's own Service gets a random ClusterIP and LoadBalancer node IPs that change with every rebuild,
# so the k3d host alias "auth.sentinel.internal" (infrastructure/k3d/sentinel.yaml) points here instead.
resource "kubernetes_service_v1" "auth_gateway" {
  metadata {
    name      = "sentinel-auth-gateway"
    namespace = "kube-system"
    labels    = { "app.kubernetes.io/part-of" = "sentinelcloud" }
  }
  spec {
    type       = "ClusterIP"
    cluster_ip = "10.43.0.250"
    selector = {
      "app.kubernetes.io/name"     = "traefik"
      "app.kubernetes.io/instance" = "traefik-kube-system"
    }
    port {
      name        = "https"
      port        = 443
      target_port = "websecure"
    }
  }
}
