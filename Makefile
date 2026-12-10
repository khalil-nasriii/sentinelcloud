# SentinelCloud: operator entry points. Run from WSL Ubuntu.
SHELL        := /bin/bash
.SHELLFLAGS  := -eu -o pipefail -c
CLUSTER      := sentinel
TOFU_STATE   := $(CURDIR)/.state
TOFU         := tofu
STAGE00      := infrastructure/opentofu/00-cluster
STAGE10      := infrastructure/opentofu/10-baseline

.PHONY: help bootstrap doctor up down start destroy status fmt validate plan

help: ## List targets
	@grep -E '^[a-z-]+:.*##' $(MAKEFILE_LIST) | awk -F':.*## ' '{printf "  %-10s %s\n", $$1, $$2}'

bootstrap: ## Install the pinned toolchain with Ansible (asks for your sudo password)
	cd infrastructure/ansible && ansible-playbook site.yml -K -e workstation_user=$$USER

doctor: ## Print every tool version
	@scripts/doctor.sh

fmt: ## Check OpenTofu formatting
	$(TOFU) fmt -check -recursive infrastructure/opentofu

validate: ## tofu validate both stages
	@for s in $(STAGE00) $(STAGE10); do $(TOFU) -chdir=$$s init -input=false -backend=false >/dev/null && $(TOFU) -chdir=$$s validate; done

up: ## Create the cluster and namespace baseline (idempotent)
	@mkdir -p $(TOFU_STATE)
	$(TOFU) -chdir=$(STAGE00) init -input=false >/dev/null
	$(TOFU) -chdir=$(STAGE00) apply -input=false -auto-approve
	$(TOFU) -chdir=$(STAGE10) init -input=false >/dev/null
	$(TOFU) -chdir=$(STAGE10) apply -input=false -auto-approve
	@$(MAKE) --no-print-directory status

plan: ## Show pending changes for both stages
	$(TOFU) -chdir=$(STAGE00) plan -input=false
	$(TOFU) -chdir=$(STAGE10) plan -input=false

down: ## Stop the cluster; keeps all data and volumes
	k3d cluster stop $(CLUSTER)

start: ## Start a stopped cluster
	k3d cluster start $(CLUSTER) --wait

destroy: ## Delete the cluster and ALL its data (asks for confirmation)
	@read -r -p "This deletes cluster '$(CLUSTER)' and all its volumes. Type the cluster name to confirm: " ans; \
	  [ "$$ans" = "$(CLUSTER)" ] || { echo "Aborted."; exit 1; }
	-$(TOFU) -chdir=$(STAGE10) destroy -input=false -auto-approve
	$(TOFU) -chdir=$(STAGE00) destroy -input=false -auto-approve

status: ## Cluster, nodes and namespaces at a glance
	@k3d cluster list
	@kubectl get nodes -o wide 2>/dev/null || echo "cluster not reachable"
	@kubectl get ns -l app.kubernetes.io/part-of=sentinelcloud 2>/dev/null || true
