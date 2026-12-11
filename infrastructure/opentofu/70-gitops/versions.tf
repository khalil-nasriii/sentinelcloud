terraform {
  required_version = ">= 1.13.0"
  backend "local" {
    path = "../../../.state/70-gitops.tfstate"
  }
  required_providers {
    helm = {
      source  = "hashicorp/helm"
      version = "~> 3.3"
    }
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = "~> 3.6"
    }
  }
}

variable "kube_context" {
  type    = string
  default = "k3d-sentinel"
}

variable "allow_github_egress" {
  description = "After the move to GitHub: let the repo-server reach github.com over HTTPS (0.0.0.0/0:443 minus private ranges)."
  type        = bool
  default     = false
}

provider "helm" {
  kubernetes = {
    config_path    = "~/.kube/config"
    config_context = var.kube_context
  }
}

provider "kubernetes" {
  config_path    = "~/.kube/config"
  config_context = var.kube_context
}
