terraform {
  required_version = ">= 1.13.0"
  backend "local" {
    path = "../../../.state/10-baseline.tfstate"
  }
  required_providers {
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = "~> 3.6"
    }
  }
}

variable "kube_context" {
  description = "kubeconfig context created by stage 00-cluster"
  type        = string
  default     = "k3d-sentinel"
}

provider "kubernetes" {
  config_path    = "~/.kube/config"
  config_context = var.kube_context
}
