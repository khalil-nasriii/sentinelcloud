terraform {
  required_version = ">= 1.13.0"
  backend "local" {
    path = "../../../.state/60-observability.tfstate"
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

variable "enable_logs" {
  description = "Stage B of M8: Loki + Alloy. Applied after the metrics stack has been measured (false = metrics only)."
  type        = bool
  default     = true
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
