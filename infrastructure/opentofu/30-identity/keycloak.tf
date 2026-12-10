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
