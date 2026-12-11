# SentinelCloud: operator entry points. Run from WSL Ubuntu.
SHELL        := /bin/bash
.SHELLFLAGS  := -eu -o pipefail -c
CLUSTER      := sentinel
TOFU_STATE   := $(CURDIR)/.state
TOFU         := tofu
STAGE00      := infrastructure/opentofu/00-cluster
STAGE10      := infrastructure/opentofu/10-baseline
STAGE20      := infrastructure/opentofu/20-platform
STAGE30      := infrastructure/opentofu/30-identity

.PHONY: help bootstrap doctor up down start destroy status fmt validate plan

help: ## List targets
	@grep -E '^[a-z-]+:.*##' $(MAKEFILE_LIST) | awk -F':.*## ' '{printf "  %-14s %s\n", $$1, $$2}'

bootstrap: ## Install the pinned toolchain with Ansible (asks for your sudo password)
	cd infrastructure/ansible && ansible-playbook site.yml -K -e workstation_user=$$USER

doctor: ## Print every tool version
	@scripts/doctor.sh

fmt: ## Check OpenTofu formatting
	$(TOFU) fmt -check -recursive infrastructure/opentofu

validate: ## tofu validate both stages
	@for s in $(STAGE00) $(STAGE10) $(STAGE20) $(STAGE30) infrastructure/opentofu/40-realm infrastructure/opentofu/50-vault infrastructure/opentofu/60-observability $(STAGE70) $(STAGE80); do $(TOFU) -chdir=$$s init -input=false -backend=false >/dev/null && $(TOFU) -chdir=$$s validate; done

up: ## Create the cluster, namespace baseline and platform operators (idempotent)
	@mkdir -p $(TOFU_STATE)
	$(TOFU) -chdir=$(STAGE00) init -input=false >/dev/null
	$(TOFU) -chdir=$(STAGE00) apply -input=false -auto-approve
	$(TOFU) -chdir=$(STAGE10) init -input=false >/dev/null
	$(TOFU) -chdir=$(STAGE10) apply -input=false -auto-approve
	$(TOFU) -chdir=$(STAGE20) init -input=false >/dev/null
	$(TOFU) -chdir=$(STAGE20) apply -input=false -auto-approve
	@$(MAKE) --no-print-directory status

plan: ## Show pending changes for both stages
	$(TOFU) -chdir=$(STAGE00) plan -input=false
	$(TOFU) -chdir=$(STAGE10) plan -input=false
	$(TOFU) -chdir=$(STAGE20) plan -input=false

down: ## Stop the cluster; keeps all data and volumes
	k3d cluster stop $(CLUSTER)

start: ## Start a stopped cluster (refreshes Docker Desktop bind mounts first: needed after a WSL/Windows restart)
	scripts/k3d-refresh-binds.sh $(CLUSTER)
	k3d cluster start $(CLUSTER) --wait --timeout 6m

destroy: ## Delete the cluster and ALL its data (asks for confirmation)
	@read -r -p "This deletes cluster '$(CLUSTER)' and all its volumes. Type the cluster name to confirm: " ans; \
	  [ "$$ans" = "$(CLUSTER)" ] || { echo "Aborted."; exit 1; }
	-$(TOFU) -chdir=$(STAGE20) destroy -input=false -auto-approve
	-$(TOFU) -chdir=$(STAGE10) destroy -input=false -auto-approve
	$(TOFU) -chdir=$(STAGE00) destroy -input=false -auto-approve
	scripts/archive-identity-state.sh

status: ## Cluster, nodes and namespaces at a glance
	@k3d cluster list
	@kubectl get nodes -o wide 2>/dev/null || echo "cluster not reachable"
	@kubectl get ns -l app.kubernetes.io/part-of=sentinelcloud 2>/dev/null || true

# ---------------------------------------------------------------- HR application (M3)
APP_DIR      := applications/hr-api
CHART        := $(APP_DIR)/chart
REGISTRY     := 127.0.0.1:5001
IMAGE        := $(REGISTRY)/hr-api
TAG          ?= $(shell git log -1 --format=%h --abbrev=12 -- $(APP_DIR) ':!$(APP_DIR)/chart')   # last commit that changed the image sources (chart excluded)
DEV_ISSUER   := $(HOME)/.sentinelcloud/dev-issuer
ENV          ?= dev
NS_dev       := development
NS_prod      := production
DEVTOOL      := docker run --rm --user $$(id -u):$$(id -g) -e SENTINEL_DEV_ISSUER_DIR=/keys

.PHONY: test build push scan deploy-dev deploy-prod seed dev-issuer token ca

test: ## Lint and unit-test the HR API (inside the pinned Python image)
	docker build --target test -t hr-api:test $(APP_DIR)

build: test ## Build the runtime image, tagged with the git SHA (refuses uncommitted app changes)
	@git diff --quiet HEAD -- $(APP_DIR) || { echo "Commit $(APP_DIR) first: the image tag must match a commit."; exit 1; }
	docker build --target runtime -t $(IMAGE):$(TAG) $(APP_DIR)

push: build ## Push the image to the k3d local registry
	docker push $(IMAGE):$(TAG)

scan: ## Trivy security gate on the image (same script as CI; fails on fixable HIGH/CRITICAL)
	scripts/trivy-gate.sh $(IMAGE):$(TAG)

dev-issuer: ## DEV ONLY: create the dev JWT key pair outside the repo (~/.sentinelcloud/dev-issuer)
	@mkdir -p $(DEV_ISSUER) && chmod 700 $(DEV_ISSUER)
	$(DEVTOOL) -v $(DEV_ISSUER):/keys hr-api:test /venv/bin/python -m tools.dev_token init

token: ## DEV ONLY: mint a token: make token USER=alice.employee ROLES="employee"
	@$(DEVTOOL) -v $(DEV_ISSUER):/keys:ro hr-api:test /venv/bin/python -m tools.dev_token mint $(USER) $(ROLES)

# deploy-dev/deploy-prod install the image named in values-<env>.yaml (the CI-signed GHCR image, by digest).
# LOCAL_IMAGE=1 uses the local build hr-api:$(TAG) instead: fine in development (signature policy in Audit),
# refused in production by verify-image-signatures-production.
LOCAL_IMAGE_SET = $(if $(filter 1,$(LOCAL_IMAGE)),--set image.repository=sentinel-registry:5000/hr-api --set image.tag=$(TAG) --set image.digest=)
deploy-dev: ## Deploy to the development namespace (Keycloak OIDC, Vault DB credentials, seeded); before M7 only
	@! kubectl -n gitops get applications.argoproj.io hr-api-dev >/dev/null 2>&1 || { echo "hr-api-dev is managed by Argo CD (M7): change image.tag in $(CHART)/values-dev.yaml, commit, make gitops-push"; exit 1; }
	helm upgrade --install hr-api $(CHART) -n $(NS_dev) -f $(CHART)/values-dev.yaml \
	  $(LOCAL_IMAGE_SET) --wait --timeout 10m

deploy-prod: ## Deploy to the production namespace (OIDC only); before M7 only
	@! kubectl -n gitops get applications.argoproj.io hr-api-prod >/dev/null 2>&1 || { echo "hr-api-prod is managed by Argo CD (M7): change image.tag in $(CHART)/values-prod.yaml, commit, make gitops-push"; exit 1; }
	helm upgrade --install hr-api $(CHART) -n $(NS_prod) -f $(CHART)/values-prod.yaml \
	  $(LOCAL_IMAGE_SET) --wait --timeout 10m

seed: ## Load synthetic data: make seed ENV=dev|prod (idempotent)
	kubectl -n $(NS_$(ENV)) exec deploy/hr-api -c api -- python -m app.seed

ca: ## Export the lab root CA certificate to ~/.sentinelcloud/sentinel-root-ca.crt (public cert only)
	@mkdir -p $(HOME)/.sentinelcloud
	kubectl -n cert-manager get secret sentinel-root-ca -o jsonpath='{.data.ca\.crt}' | base64 -d > $(HOME)/.sentinelcloud/sentinel-root-ca.crt
	@openssl x509 -in $(HOME)/.sentinelcloud/sentinel-root-ca.crt -noout -subject -enddate
	scripts/apiserver-config.sh ca   # the API server trusts Keycloak's certificate for OIDC (reloads by itself)

# ---------------------------------------------------------------- Security baseline (M4)
POLICY_DIR   := kubernetes/policies
MODE         ?= Enforce          # Audit | Enforce
GHCR_OWNER   ?= khalil-nasriii    # the GitHub account CI publishes to (placeholder "sentinelcloud-owner" in the YAML)

.PHONY: policies test-policies test-netpol test-rbac personas

policies: ## Apply Kyverno policies: make policies MODE=Audit|Enforce [GHCR_OWNER=<github-user>]
	@case "$(strip $(MODE))" in Audit|Enforce) ;; *) echo "MODE must be Audit or Enforce"; exit 1;; esac
	kubectl kustomize $(POLICY_DIR) \
	  | ACTION=$(if $(filter Audit,$(strip $(MODE))),Audit,Deny) yq '(select((.kind == "ValidatingPolicy" or .kind == "ImageValidatingPolicy") and .metadata.annotations."sentinelcloud.io/always-audit" != "true") | .spec.validationActions) = [strenv(ACTION)]' \
	  | sed -e 's#ghcr.io/sentinelcloud-owner/#ghcr.io/$(strip $(GHCR_OWNER))/#g' -e 's#github.com/sentinelcloud-owner/#github.com/$(strip $(GHCR_OWNER))/#g' \
	  | kubectl apply -f -
	@kubectl get validatingpolicies,imagevalidatingpolicies -o custom-columns=POLICY:.metadata.name,ACTIONS:.spec.validationActions,READY:.status.conditionStatus.ready

test-policies: ## Offline policy unit tests (kyverno test), the same command CI runs
	kyverno test $(POLICY_DIR)/tests

test-netpol: ## Live NetworkPolicy tests (lateral movement, egress, DNS, positive controls)
	tests/m4/netpol.sh

personas: ## Issue lab client certificates and kubeconfigs (~/.sentinelcloud/personas, 7-day validity)
	scripts/personas.sh

test-rbac: ## kubectl auth can-i matrix for every persona and the app ServiceAccounts
	tests/m4/rbac-matrix.sh

# ---------------------------------------------------------------- Identity and secrets (M5)
KC_TAG       ?= 26.8.2-s1

.PHONY: kubelogin vault-agent-image lab keycloak-image identity realm realm-plan vault-init vault-unseal vault-db-bootstrap vault-config vault-plan test-m5

kubelogin: ## Install the pinned kubelogin into ~/.local/bin without sudo (make bootstrap installs it system-wide)
	scripts/kubelogin-user.sh

VAULT_IMG    := hashicorp/vault@sha256:dfa48c2fa2b0099ccb47681ec5c4804bf5aec9d6879ecfee07ad4b92a5427ad6
VAULT_AGENT  := 18c03dcc5589b1a67eb3c7bd74d6982747f0d835a285516b87e3992f085de5a4

vault-agent-image: ## Mirror the official Vault image (pinned digest) to the lab registry for the Agent sidecar
	docker pull -q $(VAULT_IMG)
	docker tag $(VAULT_IMG) $(REGISTRY)/hashicorp/vault:2.2.2
	docker push -q $(REGISTRY)/hashicorp/vault:2.2.2
	@# the Agent Injector pins the digest of this single-platform copy (infrastructure/opentofu/30-identity/vault.tf)
	@curl -sfI -H 'Accept: application/vnd.oci.image.manifest.v1+json' -H 'Accept: application/vnd.docker.distribution.manifest.v2+json' \
	  http://$(REGISTRY)/v2/hashicorp/vault/manifests/2.2.2 | grep -qi "docker-content-digest: sha256:$(VAULT_AGENT)" \
	  && echo "registry digest matches the pin" || { echo "pushed digest differs from the pin in 30-identity/vault.tf"; exit 1; }

lab: ## Build the WHOLE lab from an empty machine state, timing each stage (scripts/rebuild.sh)
	scripts/rebuild.sh

keycloak-image: ## Build the optimized Keycloak image (official base, pinned) and push it to the lab registry
	docker build -t $(REGISTRY)/keycloak:$(KC_TAG) infrastructure/platform/keycloak
	docker push $(REGISTRY)/keycloak:$(KC_TAG)

identity: ## Deploy Keycloak and Vault (stage 30). First run: also make vault-init vault-unseal vault-db-bootstrap vault-config realm
	scripts/identity-bootstrap.sh
	$(TOFU) -chdir=$(STAGE30) init -input=false >/dev/null
	$(TOFU) -chdir=$(STAGE30) apply -input=false -auto-approve -var keycloak_image_tag=$(KC_TAG)

realm: ## Apply realm "sentinel" as code (stage 40) and provision the synthetic users
	scripts/keycloak-realm.sh apply

realm-plan: ## Drift check of the realm (exit code 0 = no changes)
	scripts/keycloak-realm.sh plan

vault-init: ## ONE TIME: initialise Vault (5 key shares, threshold 3) into ~/.sentinelcloud/vault/init.json
	scripts/vault-init.sh

vault-unseal: ## Unseal Vault with 3 key shares (needed after every Vault pod restart)
	scripts/vault-unseal.sh

vault-db-bootstrap: ## Create the "vault" PostgreSQL role in each HR database (before the first vault-config)
	scripts/vault-db-bootstrap.sh

vault-config: ## Apply Vault configuration as code (stage 50); first run also revokes the root token
	scripts/vault-config.sh

test-m5: ## Live M5 tests: MFA, role matrix with real tokens, Vault credentials and rotation
	tests/m5/iam.sh
	tests/m5/vault.sh

# ---------------------------------------------------------------- CI/CD and supply chain (M6)
PY_IMAGE     := python:3.14.11-slim-trixie@sha256:4f5e968fa5626f4e8cd05b669f930d985d25643c98017d71e4a013f42c5debe0
PIP_TOOLS    := 7.7.0
LOCAL_BIN    := $(HOME)/.local/bin

.PHONY: lock ci-tools lint-ci secrets-scan gate-demo ci

lock: ## Re-generate the hash-locked requirements*.txt from requirements*.in (pip-compile in the pinned Python image)
	docker run --rm --user $$(id -u):$$(id -g) -e HOME=/tmp -v $(CURDIR)/$(APP_DIR):/w -w /w $(PY_IMAGE) bash -c '\
	  python -m venv /tmp/v && /tmp/v/bin/pip -q install pip-tools==$(PIP_TOOLS) && \
	  for f in requirements requirements-dev; do \
	    /tmp/v/bin/pip-compile -q --generate-hashes --allow-unsafe --strip-extras --no-emit-index-url -o $$f.txt $$f.in; done'

ci-tools: ## Install the CI-only linters (actionlint, hadolint) into ~/.local/bin, sha256-verified, no sudo
	scripts/ci-tools.sh $(LOCAL_BIN) actionlint hadolint

lint-ci: ## The CI "lint" job, locally: actionlint, hadolint, tofu fmt/validate, helm lint, kyverno test
	actionlint
	hadolint $(APP_DIR)/Dockerfile infrastructure/platform/keycloak/Dockerfile
	$(MAKE) --no-print-directory fmt validate
	for env in dev prod; do helm lint $(CHART) -f $(CHART)/values-$$env.yaml --set image.tag=ci-lint; done
	$(MAKE) --no-print-directory test-policies
	tests/m8/rules.sh

secrets-scan: ## gitleaks over the WHOLE git history (the CI "secrets" job)
	gitleaks git --redact --no-banner --exit-code 1 --log-opts="--all" .

gate-demo: ## Negative test: the deliberately vulnerable image MUST fail the Trivy gate
	docker build -q -t sentinel-gate-demo:vulnerable security/trivy/demo-vulnerable
	@if scripts/trivy-gate.sh sentinel-gate-demo:vulnerable; then echo "PROBLEM: the gate let a vulnerable image through"; exit 1; \
	 else echo "OK: the gate blocked the vulnerable image"; fi

# ---------------------------------------------------------------- Observability (M8)
STAGE60      := infrastructure/opentofu/60-observability

.PHONY: observability observability-metrics test-m8 grafana-password

observability: ## Prometheus, Alertmanager, Grafana (https://grafana.localhost:8443), Loki and Alloy (stage 60)
	scripts/grafana-admin.sh
	$(TOFU) -chdir=$(STAGE60) init -input=false >/dev/null
	$(TOFU) -chdir=$(STAGE60) apply -input=false -auto-approve

observability-metrics: ## Stage A only: metrics without Loki/Alloy (saves ~0.5 GB RAM)
	scripts/grafana-admin.sh
	$(TOFU) -chdir=$(STAGE60) init -input=false >/dev/null
	$(TOFU) -chdir=$(STAGE60) apply -input=false -auto-approve -var enable_logs=false

test-m8: ## Alert rule unit tests (promtool) + live monitoring tests (NetworkPolicies, targets, Grafana, Loki)
	tests/m8/rules.sh
	tests/m8/netpol.sh

grafana-password: ## Print the Grafana break-glass admin user name and where its password is stored (not the password)
	@grep '^GRAFANA_USER=' $(HOME)/.sentinelcloud/grafana/admin.env | cut -d= -f2
	@echo "password: in $(HOME)/.sentinelcloud/grafana/admin.env (GRAFANA_PASSWORD)"

# ---------------------------------------------------------------- GitOps (M7)
STAGE70      := infrastructure/opentofu/70-gitops
GIT_MIRROR   := ext::kubectl --context k3d-$(CLUSTER) -n gitops exec -i deploy/git-mirror -c git -- %S /srv/git/sentinelcloud.git
# The repository Argo CD reads (gitops/argocd/values.yaml). https://github.com/... since 2026-12-11; before that
# the in-cluster mirror. The mirror stays deployed and is kept in step as a fallback.
GITOPS_URL   = $(shell yq '.configs.repositories.sentinelcloud.url' gitops/argocd/values.yaml)
GITOPS_GH    = $(if $(findstring https://github.com/,$(GITOPS_URL)),true,false)

.PHONY: release git-mirror-image gitops gitops-push gitops-bootstrap gitops-status gitops-repo argocd-password test-m7

git-mirror-image: ## Build, Trivy-gate and push the Git mirror image (gitops/git-mirror) to the local registry
	docker build -q -t 127.0.0.1:5001/git-mirror:2.49.1-r0 gitops/git-mirror
	scripts/trivy-gate.sh 127.0.0.1:5001/git-mirror:2.49.1-r0
	docker push -q 127.0.0.1:5001/git-mirror:2.49.1-r0

gitops: ## Argo CD (https://argocd.localhost:8443) + in-cluster Git mirror; then Argo CD owns hr-api dev/prod (stage 70)
	$(MAKE) --no-print-directory git-mirror-image
	$(TOFU) -chdir=$(STAGE10) apply -input=false -auto-approve   # namespace gitops (quota, LimitRange, default deny)
	$(TOFU) -chdir=$(STAGE70) init -input=false >/dev/null
	$(TOFU) -chdir=$(STAGE70) apply -input=false -auto-approve -var allow_github_egress=$(GITOPS_GH)
	scripts/argocd-admin.sh
	$(MAKE) --no-print-directory gitops-push gitops-bootstrap

gitops-push: ## Publish the committed main branch to Argo CD's source (GitHub origin, or the in-cluster mirror) and the mirror
	@test -z "$$(git status --porcelain -- gitops applications/hr-api/chart)" || { echo "commit gitops/ and the chart first: Argo CD deploys commits, not files"; exit 1; }
	@if [ "$(GITOPS_GH)" = true ]; then \
	  for i in 1 2 3 4; do git push origin main:main && break; echo "push failed, retry $$i"; sleep $$((i * 2)); done; \
	  test "$$(git ls-remote origin refs/heads/main | cut -f1)" = "$$(git rev-parse main)" || { echo "GitHub main != local main"; exit 1; }; fi
	kubectl -n gitops rollout status deploy/git-mirror --timeout=2m
	git -c protocol.ext.allow=always push "$(GIT_MIRROR)" main:main
	-kubectl -n gitops annotate applications.argoproj.io --all argocd.argoproj.io/refresh=normal --overwrite >/dev/null 2>&1

gitops-bootstrap: ## Apply the Argo CD projects (security boundary) and the root app-of-apps (admin, not from Git)
	kubectl apply -f gitops/bootstrap/projects.yaml -f gitops/bootstrap/root.yaml

gitops-status: ## Applications: sync status, health, deployed revision and image
	@kubectl -n gitops get applications.argoproj.io -o custom-columns='APP:.metadata.name,SYNC:.status.sync.status,HEALTH:.status.health.status,REVISION:.status.sync.revision,IMAGES:.status.summary.images'

gitops-repo: ## Point Argo CD at another Git URL: make gitops-repo URL=https://github.com/<user>/sentinelcloud.git
	@test -n "$(URL)" || { echo "usage: make gitops-repo URL=<git url>"; exit 1; }
	@# Literal replacement of the current URL. Not yq: with several files yq -i writes every document into the
	@# first file, and it reformats the YAML (both found in a dry run, tests/m10/gitops-repo-dry-run.txt).
	@old=$$(yq '.configs.repositories.sentinelcloud.url' gitops/argocd/values.yaml); \
	  test -n "$$old" -a "$$old" != null || { echo "no current URL in gitops/argocd/values.yaml"; exit 1; }; \
	  grep -rlF "$$old" gitops/argocd/values.yaml gitops/bootstrap gitops/apps | xargs sed -i "s#$$old#$(URL)#g"; \
	  echo "replaced $$old"
	@git --no-pager diff --stat -- gitops
	@echo "next: commit, push to $(URL), make gitops (stage 70 opens HTTPS egress for github.com by itself), make gitops-bootstrap"

release: ## GitOps release (CI-signed GHCR image by digest, cosign check, commit, push, wait): make release ENV=dev|prod TAG=<sha>
	@test -n "$(ENV)" -a -n "$(TAG)" || { echo "usage: make release ENV=dev|prod TAG=<image tag>"; exit 1; }
	scripts/gitops-release.sh $(ENV) $(TAG)

argocd-password: ## Print where the Argo CD break-glass admin password is stored (not the password)
	@echo "user: admin   password: in $(HOME)/.sentinelcloud/argocd/admin.env (ARGOCD_PASSWORD)"

test-m7: ## Live GitOps tests: mirror read-only, NetworkPolicies, Argo CD RBAC boundary, apps synced and healthy
	tests/m7/gitops.sh

# ---------------------------------------------------------------- Runtime security (M9)
STAGE80      := infrastructure/opentofu/80-runtime-security
FALCO_IMAGE  := falcosecurity/falco:0.45.2

.PHONY: runtime-security falco-rules-check attack-sim test-m9

falco-rules-check: ## Validate the upstream + SentinelCloud Falco rules offline with the pinned Falco image
	docker run --rm -v "$(CURDIR)/security/falco:/r:ro" --entrypoint falco $(FALCO_IMAGE) \
	  -V /etc/falco/falco_rules.yaml -V /r/sentinel-rules.yaml

runtime-security: ## Falco + API audit-log shipper in namespace runtime-security, the sec-lab target (stages 10, 20, 60, 80)
	$(MAKE) --no-print-directory falco-rules-check
	$(TOFU) -chdir=$(STAGE10) apply -input=false -auto-approve   # namespaces runtime-security and sec-lab
	$(TOFU) -chdir=$(STAGE20) apply -input=false -auto-approve   # Kyverno: PolicyExceptions (namespace kyverno only)
	$(TOFU) -chdir=$(STAGE60) apply -input=false -auto-approve   # Prometheus scrape egress, Loki ingress, Falco rules
	$(TOFU) -chdir=$(STAGE80) init -input=false >/dev/null
	$(TOFU) -chdir=$(STAGE80) apply -input=false -auto-approve

attack-sim: ## Controlled attack simulation against sec-lab/lab-target (benign commands only; see tests/m9/attack-sim.sh)
	tests/m9/attack-sim.sh

test-m9: ## Falco + alert rules offline (promtool) + live tests (exception boundary, detections, alerts, Loki, audit log)
	tests/m9/rules.sh
	tests/m9/runtime.sh

ci: ## Run the whole CI pipeline locally (everything except publish and signing, which need GitHub)
	$(MAKE) --no-print-directory secrets-scan lint-ci test
	docker build -q --target runtime -t hr-api:ci-local $(APP_DIR)
	scripts/trivy-gate.sh hr-api:ci-local out/ci-local
	$(MAKE) --no-print-directory gate-demo
