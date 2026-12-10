terraform {
  required_version = ">= 1.13.0"
  backend "local" {
    path = "../../../.state/40-realm.tfstate"
  }
  required_providers {
    keycloak = {
      source  = "keycloak/keycloak"
      version = "~> 5.11"
    }
  }
}

# Reached through 'kubectl port-forward' (make realm does this): the admin API is never routed through
# an ingress for automation. Credentials come from the environment (KEYCLOAK_USER / KEYCLOAK_PASSWORD,
# read from ~/.sentinelcloud/keycloak/bootstrap-admin.env), never from a file in Git.
variable "keycloak_url" {
  type    = string
  default = "http://127.0.0.1:18080"
}

provider "keycloak" {
  client_id = "admin-cli"
  url       = var.keycloak_url
}
