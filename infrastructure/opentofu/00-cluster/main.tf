# Stage 00: the k3d cluster lifecycle.
#
# Why terraform_data + local-exec? There is no official k3d provider. Community providers exist but lag
# behind k3d releases. k3d's own declarative config file is the source of truth for the cluster shape,
# and OpenTofu owns its lifecycle (create, replace on config change, destroy). That keeps it inside one
# plan/apply workflow alongside the rest of the infrastructure.
#
# Why a separate stage? A Kubernetes provider must not be configured from a resource created in the same
# apply: at plan time the kubeconfig does not exist yet. Stage 10-baseline runs after this one.

terraform {
  required_version = ">= 1.13.0"
  # Local state, git-ignored. It only describes a disposable lab cluster.
  backend "local" {
    path = "../../../.state/00-cluster.tfstate"
  }
}

variable "cluster_config" {
  description = "Path to the k3d config file"
  type        = string
  default     = "../../k3d/sentinel.yaml"
}

locals {
  config_path = abspath("${path.module}/${var.cluster_config}")
  config      = yamldecode(file(local.config_path))
  repo_root   = abspath("${path.module}/../../..")
  # API server files (audit policy, OIDC config) live outside Git in ~/.sentinelcloud/apiserver, because the
  # OIDC file later receives the lab CA of THIS cluster. k3d only takes absolute volume paths, hence the flag.
  apiserver_volume = "$HOME/.sentinelcloud/apiserver:/etc/sentinel/apiserver@server:*"
}

resource "terraform_data" "k3d_cluster" {
  # A semantic change to the config forces replacement (destroy + create) of the cluster.
  # The hash is of the parsed YAML, so editing comments or whitespace does not rebuild the cluster.
  triggers_replace = [sha256(jsonencode(local.config)), local.apiserver_volume]

  input = {
    name   = local.config.metadata.name
    config = local.config_path
  }

  provisioner "local-exec" {
    command = "'${local.repo_root}/scripts/apiserver-config.sh' init && k3d cluster create --config '${self.input.config}' --volume \"${local.apiserver_volume}\""
  }

  provisioner "local-exec" {
    when    = destroy
    command = "k3d cluster delete '${self.input.name}'"
  }
}

output "cluster_name" {
  value = terraform_data.k3d_cluster.output.name
}

output "kube_context" {
  value = "k3d-${terraform_data.k3d_cluster.output.name}"
}
