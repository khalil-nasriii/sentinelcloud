terraform {
  required_version = ">= 1.13.0"
  backend "local" {
    path = "../../../.state/50-vault.tfstate"
  }
  required_providers {
    vault = {
      source  = "hashicorp/vault"
      version = "~> 5.14"
    }
  }
}

# Reached through 'kubectl port-forward svc/vault 8200' (make vault-config does this), TLS verified
# against the lab root CA. The token comes from VAULT_TOKEN: the initial root token once, then the
# platform-admin token (~/.sentinelcloud/vault/admin-token). Never from a file in Git.
variable "vault_addr" {
  type    = string
  default = "https://127.0.0.1:8200"
}

provider "vault" {
  address          = var.vault_addr
  ca_cert_file     = pathexpand("~/.sentinelcloud/sentinel-root-ca.crt")
  skip_child_token = true
}
