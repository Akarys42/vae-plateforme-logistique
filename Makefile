# Work session lifecycle.
#   make up ENV=preprod       create the environment at the start of a session (timed)
#   make down ENV=preprod     destroy it at the end of the session, then run check
#   make check                list remaining billable resources (must be empty)
#   make plan ENV=preprod     show what "make up" would change, without applying
#   make outputs ENV=preprod  write the Terraform outputs consumed by Ansible
#   make test                 offline tests of the Terraform code (no AWS access)
#   make lint                 format, validation and security analysis (Checkov)
#   make ansible-deps         install ansible-core, the collections, ansible-lint and Molecule
#   make vault-init ENV=...   generate the encrypted secrets of an environment (once)
#   make vault-edit ENV=...   view or change those secrets
#   make inventory ENV=...    show the dynamic inventory
#   make config ENV=...       configure the servers and create the cluster (timed)
#   make config-check ENV=... dry run of the same (--check --diff), changes nothing
#   make helm-deps            install helmfile and the helm-diff plugin (checked downloads)
#   make platform ENV=...     install the cluster components with Helm (tunnel open, timed)
#   make platform-diff ENV=... what "make platform" would change, changes nothing
#   make platform-lint        render the platform without cluster nor vault, check the schemas
#   make audit ENV=... LABEL=before|after   Lynis audit of every server
#   make tunnel ENV=...       SSH tunnel to the Kubernetes API (kubectl from the workstation)
#   make ssh ENV=...          pick a server in a list and open an SSH session on it
#   make platform-check ENV=... [ISSUER=letsencrypt-production] [KEEP=true]
#                             phase 3 proofs: Pod Security, NetworkPolicy, EBS volume, HTTPS (tunnel open)
#   make lint-ansible         ansible-lint
#   make molecule             role tests in a container (Docker)
#   make app-test             API tests (in the build image, Docker)
#   make app-build            build the API and front images (tag: Git commit)
#   make app-scan             Trivy analysis of the images, fails on a critical vulnerability
#   make app-local-up         whole application on the workstation (Docker Compose, free)
#   make app-local-down       stop it and delete its data
#   make app-lint             helm lint, rendering and schema validation of the chart
#   make app-push             push the images of a clean commit to ECR
#   make app-seal ENV=...     seal the application secrets from the vault
#   make app-tokens ENV=...   show the API write and admin tokens from the vault
#   make app-deploy ENV=... [ISSUER=letsencrypt-production] [HELM_ARGS="--set ..."]
#                             Helm deployment (tunnel open)
#   make app-check ENV=...    phase 4 proofs: spreading, probes, autoscaler, budgets, HTTPS
#   make db-check ENV=...     phase 5 proofs: replication, WAL archive, backups, EBS snapshots
#   make db-backup ENV=...    on-demand base backup of the database to S3
#   make db-snapshot ENV=...  on-demand EBS snapshot of the database volumes
#   make db-restore-test ENV=... [KEEP=true]   timed point-in-time restore (namespace restore)
#   make github-setup         GitHub environments, secrets and variables of the pipelines
#   make lint-ci              actionlint and shellcheck of the workflows and scripts
#   make lint-monitoring      promtool: rules, rule unit tests, dashboard queries (offline)
#   make monitoring-check ENV=...  phase 7 proofs: replicas and zones, targets, SLO, alerts
#   make grafana ENV=...      Grafana on http://localhost:3000 (tunnel open; prints the password)
#   make prometheus ENV=...   Prometheus on http://localhost:9090 (tunnel open)
#   make alertmanager ENV=... Alertmanager on http://localhost:9093 (tunnel open)
#   make alert-test ENV=...   outage, alert and e-mail, timed (SLO3)
#   make monitoring-access ENV=...  public addresses of the monitoring and Grafana break-glass password
#   make traffic ENV=local|preprod|prod [RATE=2] [DURATION=10m] [WRITE_RATIO=0.2] [CONFIRM=yes]
#                             simulated reads and writes on the public API, Ctrl+C to stop

ENV     ?= preprod
PROFILE ?= vae-admin
REGION  ?= eu-west-3
PROJECT := vae-plateforme-logistique
TF_DIR  := terraform/platform
TF      := terraform -chdir=$(TF_DIR)
TF_VARS  = -var-file=environments/$(ENV).tfvars $(EXTRA_VARS)
LOG_DIR := .logs

# State bucket of the foundation stack. Its name holds the account ID, which is
# therefore read at run time instead of being committed.
STATE_BUCKET ?= $(PROJECT)-tfstate-$$(aws sts get-caller-identity --query Account --output text)

# Administrator SSH key installed on the instances, and current public address allowed
# on the bastion (SEC2). Both can be overridden: make up ADMIN_CIDR=198.51.100.7/32
SSH_PUBLIC_KEY ?= $(HOME)/.ssh/vae-plateforme.pub
ADMIN_CIDR     ?= $$(curl -fsS https://checkip.amazonaws.com)/32
# Key of the pipelines (phase 6, make github-setup), added by cloud-init when it exists.
PIPELINE_SSH_PUBLIC_KEY ?= $(HOME)/.ssh/vae-pipeline.pub
TF_ACCESS_VARS  = TF_VAR_admin_cidrs="[\"$(ADMIN_CIDR)\"]" TF_VAR_ssh_public_key="$$(cat $(SSH_PUBLIC_KEY))" \
	$(if $(wildcard $(PIPELINE_SSH_PUBLIC_KEY)),TF_VAR_pipeline_ssh_public_key="$$(cat $(PIPELINE_SSH_PUBLIC_KEY))")
# Destruction must never be blocked by a missing key or an offline address lookup:
# these placeholders pass validation and are not used to delete anything.
TF_DESTROY_VARS = TF_VAR_admin_cidrs='["192.0.2.1/32"]' TF_VAR_ssh_public_key='ssh-ed25519 unused-on-destroy'

# Ansible: run from ansible/ with its own configuration file (also honoured when the
# repository sits in a world-writable folder, e.g. /mnt/c under WSL). The vault
# password stays outside the repository.
ANSIBLE_DIR         := ansible
VAULT_PASSWORD_FILE ?= $(HOME)/.config/vae-plateforme/vault-password
SSH_PRIVATE_KEY     ?= $(basename $(SSH_PUBLIC_KEY))
LABEL               ?= after
ANSIBLE_ENV = cd $(ANSIBLE_DIR) && ANSIBLE_CONFIG=$(CURDIR)/$(ANSIBLE_DIR)/ansible.cfg \
	$(if $(wildcard $(VAULT_PASSWORD_FILE)),ANSIBLE_VAULT_PASSWORD_FILE=$(VAULT_PASSWORD_FILE)) \
	SSH_PRIVATE_KEY_FILE=$(SSH_PRIVATE_KEY) SSH_PUBLIC_KEY_FILE=$(SSH_PUBLIC_KEY) \
	PIPELINE_SSH_PUBLIC_KEY_FILE=$(PIPELINE_SSH_PUBLIC_KEY)
ANSIBLE_INV = -i inventories/$(ENV)

export AWS_PROFILE := $(PROFILE)
export AWS_REGION  := $(REGION)
# The AWS CLI reads AWS_DEFAULT_REGION (AWS_REGION is for Terraform and the SDKs): both
# are set, so that no target depends on "aws configure". Override: make ... REGION=...
export AWS_DEFAULT_REGION := $(REGION)

SHELL       := /bin/bash
.SHELLFLAGS := -o pipefail -c

.PHONY: help login init plan up down check outputs test lint \
	ansible-deps vault-init vault-edit inventory config config-check audit tunnel ssh \
	helm-deps platform platform-diff platform-lint platform-check \
	lint-ansible molecule app-test app-build app-scan app-local-up app-local-down \
	app-lint app-push app-seal app-tokens app-deploy app-check \
	db-check db-backup db-snapshot db-restore-test github-setup lint-ci \
	lint-monitoring monitoring-check grafana prometheus alertmanager alert-test \
	monitoring-access traffic

help:
	@sed -n 's/^#   //p' $(MAKEFILE_LIST)

login:
	aws sso login --profile $(PROFILE)

init:
	$(TF) init -input=false -reconfigure -backend-config="bucket=$(STATE_BUCKET)"
	$(TF) workspace select -or-create $(ENV)

plan: init
	$(TF_ACCESS_VARS) $(TF) plan -input=false $(TF_VARS)

# Plan first, confirm, then apply the saved plan: the measured duration (OBJ2, task
# 1.7) only covers the creation itself. The log goes to .logs/ (ignored by Git).
up: init
	@test -f $(SSH_PUBLIC_KEY) || { echo "Missing $(SSH_PUBLIC_KEY): ssh-keygen -t ed25519 -f $(basename $(SSH_PUBLIC_KEY))"; exit 1; }
	$(TF_ACCESS_VARS) $(TF) plan -input=false $(TF_VARS) -out=$(ENV).tfplan
	@read -r -p "Apply this plan to $(ENV)? [y/N] " answer && [ "$$answer" = y ]
	@mkdir -p $(LOG_DIR); log=$(LOG_DIR)/up-$(ENV)-$$(date +%Y%m%d-%H%M%S).log; \
	start=$$(date +%s); echo "== apply started  $$(date -Iseconds)" | tee $$log; \
	$(TF) apply -input=false $(ENV).tfplan 2>&1 | tee -a $$log; \
	echo "== apply finished $$(date -Iseconds), $$(( $$(date +%s) - start )) s" | tee -a $$log

down: init
	@mkdir -p $(LOG_DIR); log=$(LOG_DIR)/down-$(ENV)-$$(date +%Y%m%d-%H%M%S).log; \
	start=$$(date +%s); echo "== destroy started  $$(date -Iseconds)" | tee $$log; \
	$(TF_DESTROY_VARS) $(TF) destroy $(TF_VARS) 2>&1 | tee -a $$log; \
	echo "== destroy finished $$(date -Iseconds), $$(( $$(date +%s) - start )) s" | tee -a $$log
	@# EBS volumes created by the cluster (phase 3) are unknown to Terraform.
	./scripts/delete-volumes.sh $(ENV) $(PROFILE) $(REGION)
	@# The next instances get new SSH host keys (Ansible and make ssh).
	rm -f $(ANSIBLE_DIR)/.ansible/known_hosts-$(ENV) $(ANSIBLE_DIR)/.ansible/known_hosts-$(ENV).old
	./scripts/check-billable.sh $(PROFILE) $(REGION)

check:
	./scripts/check-billable.sh $(PROFILE) $(REGION)

outputs: init
	@mkdir -p ansible/inventories/generated
	$(TF) output -json > ansible/inventories/generated/$(ENV).json
	@echo "Written to ansible/inventories/generated/$(ENV).json"

test:
	$(TF) init -input=false -backend=false
	TF_WORKSPACE=preprod $(TF) test

lint:
	terraform fmt -check -recursive terraform
	$(TF) init -input=false -backend=false
	$(TF) validate
	@if command -v checkov >/dev/null; then checkov -d $(TF_DIR) --config-file $(TF_DIR)/.checkov.yaml; \
	else echo "checkov not installed (pip install checkov): security analysis skipped."; fi

# --- Ansible (phase 2) ---------------------------------------------------------------

ansible-deps:
	pip install -r $(ANSIBLE_DIR)/requirements.txt
	cd $(ANSIBLE_DIR) && ANSIBLE_CONFIG=$(CURDIR)/$(ANSIBLE_DIR)/ansible.cfg ansible-galaxy collection install -r requirements.yml -p .ansible/collections

vault-init:
	ANSIBLE_CONFIG=$(CURDIR)/$(ANSIBLE_DIR)/ansible.cfg ./scripts/init-vault.sh $(ENV) $(VAULT_PASSWORD_FILE)

vault-edit:
	$(ANSIBLE_ENV) ansible-vault edit inventories/$(ENV)/group_vars/all/vault.yml

inventory:
	$(ANSIBLE_ENV) ansible-inventory $(ANSIBLE_INV) --graph

# Timed like "make up" (OBJ2). Run it twice: the second run must end with changed=0
# on every host (idempotence).
config:
	@mkdir -p $(LOG_DIR) $(ANSIBLE_DIR)/.ansible; log=$(CURDIR)/$(LOG_DIR)/config-$(ENV)-$$(date +%Y%m%d-%H%M%S).log; \
	start=$$(date +%s); echo "== config started  $$(date -Iseconds)" | tee $$log; \
	($(ANSIBLE_ENV) ansible-playbook $(ANSIBLE_INV) site.yml $(ANSIBLE_ARGS)) 2>&1 | tee -a $$log; rc=$$?; \
	echo "== config finished $$(date -Iseconds), $$(( $$(date +%s) - start )) s" | tee -a $$log; exit $$rc

# Same playbook as "make config" and as the config pipeline, in dry run: the
# changes are shown, nothing is changed. Needs an environment already configured.
config-check:
	@mkdir -p $(LOG_DIR) $(ANSIBLE_DIR)/.ansible; log=$(CURDIR)/$(LOG_DIR)/config-check-$(ENV)-$$(date +%Y%m%d-%H%M%S).log; \
	($(ANSIBLE_ENV) ansible-playbook $(ANSIBLE_INV) site.yml --check --diff $(ANSIBLE_ARGS)) 2>&1 | tee $$log

audit:
	@mkdir -p $(ANSIBLE_DIR)/.ansible
	$(ANSIBLE_ENV) ansible-playbook $(ANSIBLE_INV) audit.yml -e audit_label=$(LABEL)

# Keeps a local port open to the private API through the bastion. In another terminal:
# KUBECONFIG=ansible/.kube/kubeconfig-preprod kubectl get nodes -o wide
tunnel:
	ssh -N -i $(SSH_PRIVATE_KEY) \
	  -o UserKnownHostsFile=$(ANSIBLE_DIR)/.ansible/known_hosts-$(ENV) -o StrictHostKeyChecking=accept-new \
	  -o ExitOnForwardFailure=yes -o ServerAliveInterval=30 \
	  -L 6443:api.$(ENV).vae-ambre-bertucci.eu:6443 ubuntu@bastion.$(ENV).vae-ambre-bertucci.eu

ssh:
	@./scripts/ssh-node.sh $(ENV) $(SSH_PRIVATE_KEY)

lint-ansible:
	cd $(ANSIBLE_DIR) && ANSIBLE_CONFIG=$(CURDIR)/$(ANSIBLE_DIR)/ansible.cfg ansible-lint

molecule:
	cd $(ANSIBLE_DIR) && ANSIBLE_CONFIG=$(CURDIR)/$(ANSIBLE_DIR)/ansible.cfg molecule test

# --- Application (phase 4) -------------------------------------------------------------
# Images are tagged with the Git commit: the ECR repositories are immutable, so a tag
# always designates the same image. Uncommitted changes give a "-dirty" tag, built and
# scanned locally but never pushed.
APP_DIR    := app
CHART      := helm/logistics
APP_TAG    ?= $(shell git rev-parse --short=12 HEAD 2>/dev/null)$(shell git diff --quiet HEAD 2>/dev/null || echo -dirty)
REGISTRY    = $$(aws sts get-caller-identity --region $(REGION) --query Account --output text).dkr.ecr.$(REGION).amazonaws.com
# Database backup bucket of the environment (Terraform module storage, phase 5).
BACKUP_BUCKET = $(PROJECT)-env-$(ENV)-backups-$$(aws sts get-caller-identity --region $(REGION) --query Account --output text)
KUBECONFIG_FILE := $(ANSIBLE_DIR)/.kube/kubeconfig-$(ENV)
HELM       ?= helm
KUBECTL    ?= kubectl
TRIVY_IMAGE := docker.io/aquasec/trivy:0.77.0
TRIVY       = docker run --rm -v /var/run/docker.sock:/var/run/docker.sock \
	-v $(HOME)/.cache/trivy:/root/.cache $(TRIVY_IMAGE)
APP_COMPONENTS := api front

app-test:
	docker build --target test --tag logistics-api:test $(APP_DIR)/api

app-build:
	@for c in $(APP_COMPONENTS); do \
	  docker build --build-arg APP_VERSION=$(APP_TAG) --tag logistics-$$c:$(APP_TAG) \
	    --tag logistics-$$c:local $(APP_DIR)/$$c || exit 1; \
	done
	@docker image ls --format 'table {{.Repository}}:{{.Tag}}\t{{.Size}}' | grep -E '^(REPOSITORY|logistics-(api|front):$(APP_TAG))'

# Report of the high and critical vulnerabilities in .logs/ (proof of the image scan); the
# target fails on a critical one that has a fix, like the app pipeline (phase 6).
app-scan:
	@mkdir -p $(LOG_DIR) $(HOME)/.cache/trivy
	@for c in $(APP_COMPONENTS); do \
	  log=$(LOG_DIR)/trivy-$$c-$(APP_TAG).txt; \
	  $(TRIVY) image --quiet --scanners vuln --severity HIGH,CRITICAL logistics-$$c:$(APP_TAG) | tee $$log; \
	  $(TRIVY) image --quiet --scanners vuln --severity CRITICAL --ignore-unfixed --exit-code 1 \
	    --format table logistics-$$c:$(APP_TAG) > /dev/null || { echo "Critical vulnerability in logistics-$$c, see $$log"; exit 1; }; \
	done

app-local-up: app-build
	APP_VERSION=$(APP_TAG) docker compose --file $(APP_DIR)/compose.yaml up --detach
	@# "up --wait" would fail on the migrate and seed containers, which exit when done.
	@for i in $$(seq 60); do curl -fs -o /dev/null http://localhost:8000/api/parcels/LGT000000042 && break; sleep 2; done
	@docker compose --file $(APP_DIR)/compose.yaml ps --all --format 'table {{.Service}}\t{{.Status}}'
	@echo "Front: http://localhost:8000/  API: http://localhost:8000/api/version  (test parcel LGT000000042)"

app-local-down:
	docker compose --file $(APP_DIR)/compose.yaml down --volumes

# kubeconform (optional) validates the rendered manifests, CRDs included.
app-lint:
	@mkdir -p $(LOG_DIR)
	$(HELM) lint $(CHART) --values $(CHART)/environments/preprod.yaml --values $(CHART)/ci-values.yaml
	@$(HELM) template logistics $(CHART) --namespace app --values $(CHART)/environments/preprod.yaml \
	  --values $(CHART)/ci-values.yaml > $(LOG_DIR)/logistics-rendered.yaml
	@if command -v kubeconform >/dev/null; then kubeconform -strict -summary \
	  -schema-location default \
	  -schema-location 'https://raw.githubusercontent.com/datreeio/CRDs-catalog/main/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json' \
	  $(LOG_DIR)/logistics-rendered.yaml; \
	else echo "kubeconform not installed: schema validation skipped."; fi

app-push:
	@case "$(APP_TAG)" in ""|*-dirty) echo "Commit your changes first: only a clean commit is pushed."; exit 1;; esac
	@# Temporary Docker configuration without credential helper: the ECR token is too
	@# large for the Windows credential store ("The stub received bad data") and is
	@# only valid for 12 hours, so it is not kept after the push.
	@cfg=$$(mktemp -d); trap 'rm -rf "$$cfg"' EXIT; registry=$(REGISTRY); \
	aws ecr get-login-password --region $(REGION) | DOCKER_CONFIG=$$cfg docker login --username AWS --password-stdin $$registry && \
	for c in $(APP_COMPONENTS); do \
	  docker tag logistics-$$c:$(APP_TAG) $$registry/vae/$$c:$(APP_TAG) && \
	  DOCKER_CONFIG=$$cfg docker push $$registry/vae/$$c:$(APP_TAG) || exit 1; \
	done

app-seal:
	./scripts/seal-secrets.sh $(ENV) $(VAULT_PASSWORD_FILE)

# Prints the tokens in clear to the terminal only: for the scanners (write token) and
# the admin page or Swagger (admin token). Nothing is written to disk or to the logs.
APP_VAULT_FILE = $(ANSIBLE_DIR)/inventories/$(ENV)/group_vars/all/vault.yml
app-tokens:
	@test -f $(APP_VAULT_FILE) || { echo "Missing $(APP_VAULT_FILE): make vault-init ENV=$(ENV)"; exit 1; }
	@test -f $(VAULT_PASSWORD_FILE) || { echo "Missing vault password file $(VAULT_PASSWORD_FILE)"; exit 1; }
	@ansible-vault view --vault-password-file $(VAULT_PASSWORD_FILE) $(APP_VAULT_FILE) | python3 -c '\
	import sys, yaml; v = yaml.safe_load(sys.stdin) or {}; \
	k = {"write": "vault_app_api_write_token", "admin": "vault_app_api_admin_token"}; \
	m = [n for n in k.values() if not v.get(n)]; \
	m and sys.exit("Missing in the vault: " + ", ".join(m) + ". Run: make vault-init ENV=$(ENV)"); \
	[print(f"{label:<6} {v[n]}") for label, n in k.items()]'

# Needs "make tunnel ENV=..." in another terminal. Timed like "make up" (OBJ3): the
# release is rolled back automatically if it does not become ready (HA9).
APP_ISSUER_ARG = $(if $(filter command line,$(origin ISSUER)),--set ingress.clusterIssuer=$(ISSUER))
app-deploy:
	@test -f $(CHART)/environments/$(ENV).secrets.yaml || { echo "Missing sealed secrets: make app-seal ENV=$(ENV)"; exit 1; }
	@mkdir -p $(LOG_DIR); log=$(LOG_DIR)/app-deploy-$(ENV)-$$(date +%Y%m%d-%H%M%S).log; \
	start=$$(date +%s); echo "== deploy $(APP_TAG) started  $$(date -Iseconds)" | tee $$log; \
	KUBECONFIG=$(KUBECONFIG_FILE) $(HELM) upgrade logistics $(CHART) --install --namespace app \
	  --values $(CHART)/environments/$(ENV).yaml --values $(CHART)/environments/$(ENV).secrets.yaml \
	  --set global.imageRegistry=$(REGISTRY) --set global.imageTag=$(APP_TAG) $(APP_ISSUER_ARG) \
	  --set database.backup.bucket=$(BACKUP_BUCKET) $(HELM_ARGS) \
	  --rollback-on-failure --wait --timeout 15m 2>&1 | tee -a $$log; rc=$$?; \
	echo "== deploy finished $$(date -Iseconds), $$(( $$(date +%s) - start )) s" | tee -a $$log; exit $$rc

app-check:
	@mkdir -p $(LOG_DIR); log=$(LOG_DIR)/app-check-$(ENV)-$$(date +%Y%m%d-%H%M%S).log; \
	KUBECONFIG=$(KUBECONFIG_FILE) KUBECTL=$(KUBECTL) ./scripts/app-check.sh $(ENV) 2>&1 | tee $$log

# --- Cluster platform (phases 3 and 7): Helm, through helmfile ----------------------------
# Everything inside the cluster except the application: helm/platform/helmfile.yaml.gotmpl.
# Needs "make tunnel ENV=..." in another terminal, like the application. helmfile reads
# the secrets in the Ansible vault (ansible-vault, same password file as "make config").
PLATFORM_DIR := helm/platform
HELMFILE     ?= helmfile
PLATFORM_ENV  = cd $(PLATFORM_DIR) && KUBECONFIG=$(CURDIR)/$(KUBECONFIG_FILE) \
	ANSIBLE_CONFIG=$(CURDIR)/$(ANSIBLE_DIR)/ansible.cfg \
	$(if $(wildcard $(VAULT_PASSWORD_FILE)),ANSIBLE_VAULT_PASSWORD_FILE=$(VAULT_PASSWORD_FILE))

helm-deps:
	./scripts/install-helmfile.sh

# Timed like "make config" (OBJ2). Only the releases that differ from the cluster are
# upgraded: a second run changes nothing. Secrets are left out of the displayed changes.
platform:
	@test -f $(KUBECONFIG_FILE) || { echo "Missing $(KUBECONFIG_FILE): make config ENV=$(ENV)"; exit 1; }
	@mkdir -p $(LOG_DIR); log=$(CURDIR)/$(LOG_DIR)/platform-$(ENV)-$$(date +%Y%m%d-%H%M%S).log; \
	start=$$(date +%s); echo "== platform started  $$(date -Iseconds)" | tee $$log; \
	($(PLATFORM_ENV) $(HELMFILE) --environment $(ENV) apply --suppress-secrets --skip-diff-validation-on-install --context 3 $(HELMFILE_ARGS)) 2>&1 | tee -a $$log; rc=$$?; \
	echo "== platform finished $$(date -Iseconds), $$(( $$(date +%s) - start )) s" | tee -a $$log; exit $$rc

platform-diff:
	@test -f $(KUBECONFIG_FILE) || { echo "Missing $(KUBECONFIG_FILE): make config ENV=$(ENV)"; exit 1; }
	@mkdir -p $(LOG_DIR); log=$(CURDIR)/$(LOG_DIR)/platform-diff-$(ENV)-$$(date +%Y%m%d-%H%M%S).log; \
	($(PLATFORM_ENV) $(HELMFILE) --environment $(ENV) diff --suppress-secrets --skip-diff-validation-on-install --context 3 $(HELMFILE_ARGS)) 2>&1 | tee $$log

# Offline (pull requests): every release rendered with the preprod values and fake
# secrets (environment "ci"); kubeconform (optional) checks the manifests and the custom
# resources (ClusterIssuer, PrometheusRule...) against the CRD catalog.
platform-lint:
	@mkdir -p $(LOG_DIR)
	cd $(PLATFORM_DIR) && $(HELMFILE) --environment ci lint
	cd $(PLATFORM_DIR) && $(HELMFILE) --environment ci template --skip-tests > $(CURDIR)/$(LOG_DIR)/platform-rendered.yaml
	@if command -v kubeconform >/dev/null; then kubeconform -strict -summary -skip CustomResourceDefinition \
	  -schema-location default \
	  -schema-location 'https://raw.githubusercontent.com/datreeio/CRDs-catalog/main/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json' \
	  $(LOG_DIR)/platform-rendered.yaml; \
	else echo "kubeconform not installed: schema validation skipped."; fi

# Phase 3 proofs, after "make platform". Let's Encrypt staging by
# default (production allows 5 certificates per week for the same name); KEEP=true
# leaves the test page online to look at its certificate in a browser.
ISSUER ?= letsencrypt-staging
KEEP   ?= false
platform-check:
	@mkdir -p $(LOG_DIR); log=$(LOG_DIR)/platform-check-$(ENV)-$$(date +%Y%m%d-%H%M%S).log; \
	KUBECONFIG=$(KUBECONFIG_FILE) KUBECTL=$(KUBECTL) ./scripts/platform-check.sh $(ENV) $(ISSUER) $(KEEP) 2>&1 | tee $$log

# --- Data (phase 5) ----------------------------------------------------------------------
# All need "make tunnel ENV=..." in another terminal; logs in .logs/ like the other proofs.
db-check:
	@mkdir -p $(LOG_DIR); log=$(LOG_DIR)/db-check-$(ENV)-$$(date +%Y%m%d-%H%M%S).log; \
	KUBECONFIG=$(KUBECONFIG_FILE) KUBECTL=$(KUBECTL) ./scripts/db-check.sh $(ENV) 2>&1 | tee $$log

# A base backup outside the daily schedule (before a risky change, or for a restore test).
db-backup:
	@name=logistics-db-manual-$$(date -u +%Y%m%d-%H%M%S); \
	printf '%s\n' 'apiVersion: postgresql.cnpg.io/v1' 'kind: Backup' "metadata: { name: $$name }" \
	  'spec: { cluster: { name: logistics-db }, method: plugin, target: prefer-standby,' \
	  '  pluginConfiguration: { name: barman-cloud.cloudnative-pg.io } }' | \
	KUBECONFIG=$(KUBECONFIG_FILE) $(KUBECTL) --namespace app create --filename - && \
	echo "Waiting for $$name (up to 15 minutes)..." && \
	KUBECONFIG=$(KUBECONFIG_FILE) $(KUBECTL) --namespace app wait backup/$$name \
	  --for=jsonpath='{.status.phase}'=completed --timeout=15m && \
	KUBECONFIG=$(KUBECONFIG_FILE) $(KUBECTL) --namespace app get backups

db-snapshot:
	./scripts/db-snapshot.sh $(ENV) $(PROFILE) $(REGION)

# Timed (SLO5, RTO 30 minutes); KEEP=true keeps the restored cluster to look at it.
db-restore-test:
	@mkdir -p $(LOG_DIR); log=$(LOG_DIR)/db-restore-test-$(ENV)-$$(date +%Y%m%d-%H%M%S).log; \
	KUBECONFIG=$(KUBECONFIG_FILE) KUBECTL=$(KUBECTL) ./scripts/db-restore-test.sh $(ENV) $(KEEP) 2>&1 | tee $$log

# --- Pipelines (phase 6) -------------------------------------------------------------------
# GitHub environments, secrets and variables used by .github/workflows/ (needs gh auth
# login). Idempotent: rerun it when the public address of the workstation changes.
github-setup:
	./scripts/setup-github.sh $(PROFILE) $(VAULT_PASSWORD_FILE) $(SSH_PUBLIC_KEY)

# The same checks as the pipelines run on their own code, before a push.
lint-ci:
	@if command -v actionlint >/dev/null; then actionlint; \
	else echo "actionlint not installed (https://github.com/rhysd/actionlint): skipped."; fi
	shellcheck scripts/*.sh scripts/ci/*.sh

# --- Monitoring (phase 7) ------------------------------------------------------------------
# Offline, like the platform pipeline: promtool from the Prometheus release archive.
lint-monitoring:
	./scripts/monitoring-lint.sh

monitoring-check:
	@mkdir -p $(LOG_DIR); log=$(LOG_DIR)/monitoring-check-$(ENV)-$$(date +%Y%m%d-%H%M%S).log; \
	KUBECONFIG=$(KUBECONFIG_FILE) KUBECTL=$(KUBECTL) ./scripts/monitoring-check.sh $(ENV) 2>&1 | tee $$log

# Direct access to the web interfaces, without the Ingress nor Cognito (before the
# certificates are issued, or if Cognito cannot be reached): kubectl port-forward goes
# through the SSH tunnel of "make tunnel" and the Kubernetes API. Ctrl+C to close.
grafana:
	@test -f $(APP_VAULT_FILE) && test -f $(VAULT_PASSWORD_FILE) && \
	ansible-vault view --vault-password-file $(VAULT_PASSWORD_FILE) $(APP_VAULT_FILE) | python3 -c '\
	import sys, yaml; v = yaml.safe_load(sys.stdin) or {}; \
	print("Grafana: http://localhost:3000  user: admin  password:", v.get("vault_grafana_admin_password", "(missing: make vault-init)"))' || true
	KUBECONFIG=$(KUBECONFIG_FILE) $(KUBECTL) --namespace monitoring port-forward service/grafana 3000:80

prometheus:
	@echo "Prometheus: http://localhost:9090"
	KUBECONFIG=$(KUBECONFIG_FILE) $(KUBECTL) --namespace monitoring port-forward service/monitoring-prometheus 9090:9090

alertmanager:
	@echo "Alertmanager: http://localhost:9093"
	KUBECONFIG=$(KUBECONFIG_FILE) $(KUBECTL) --namespace monitoring port-forward service/monitoring-alertmanager 9093:9093

# Public addresses (Ingress, Cognito sign-in) and the password of the local Grafana
# "admin" account, read from the vault and printed to the terminal only, like app-tokens.
# The Cognito accounts have their own password (temporary one e-mailed by Cognito,
# changed at the first sign-in, with a TOTP code): it is in no file of the project.
MONITORING_ENV_FILE = $(PLATFORM_DIR)/environments/$(ENV).yaml
monitoring-access:
	@test -f $(APP_VAULT_FILE) || { echo "Missing $(APP_VAULT_FILE): make vault-init ENV=$(ENV)"; exit 1; }
	@test -f $(VAULT_PASSWORD_FILE) || { echo "Missing vault password file $(VAULT_PASSWORD_FILE)"; exit 1; }
	@ansible-vault view --vault-password-file $(VAULT_PASSWORD_FILE) $(APP_VAULT_FILE) | python3 -c '\
	import sys, yaml; v = yaml.safe_load(sys.stdin) or {}; \
	hosts = yaml.safe_load(open("$(MONITORING_ENV_FILE)"))["monitoringHosts"]; \
	m = [n for n in ("vault_grafana_admin_password", "vault_monitoring_oidc_issuer") if not v.get(n)]; \
	m and sys.exit("Missing in the vault: " + ", ".join(m) + ". Run: make vault-init ENV=$(ENV)"); \
	[print(f"{name:<13} https://{host}") for name, host in hosts.items()]; \
	print("Sign-in       Cognito account (group admins: all three, viewers: Grafana and Prometheus)"); \
	print("Break glass   Grafana local account  user: admin  password:", v["vault_grafana_admin_password"])'

# Interactive: press Enter when the alert e-mail arrives. Log in .logs/ for the proofs.
alert-test:
	@mkdir -p $(LOG_DIR); log=$(LOG_DIR)/alert-test-$(ENV)-$$(date +%Y%m%d-%H%M%S).log; \
	KUBECONFIG=$(KUBECONFIG_FILE) KUBECTL=$(KUBECTL) ./scripts/alert-test.sh $(ENV) 2>&1 | tee $$log

# Simulated users on the public API: reads and writes at a moderate rate (feeds the SLO2
# dashboards, the database and its WAL archive). No tunnel needed: public address only.
# ENV=local targets the application of "make app-local-up" (free). The tokens go from the
# vault to the script through its environment only. Ctrl+C stops it cleanly (summary).
# Production keeps the fictitious parcels (no endpoint deletes them): CONFIRM=yes needed.
RATE         ?= 2
DURATION     ?= 0
WRITE_RATIO  ?= 0.2
CONFIRM      ?= no
TRAFFIC_ARGS ?=
traffic:
	@if [[ "$(ENV)" == prod && "$(CONFIRM)" != yes ]]; then \
	  echo "Production: the simulated parcels stay in the database. Rerun with CONFIRM=yes"; exit 1; fi
	@mkdir -p $(LOG_DIR); log=$(LOG_DIR)/traffic-$(ENV)-$$(date +%Y%m%d-%H%M%S).log; \
	if [[ "$(ENV)" == local ]]; then \
	  url=http://localhost:8000; write=local-only-token; admin=local-only-admin-token; \
	else \
	  test -f $(APP_VAULT_FILE) || { echo "Missing $(APP_VAULT_FILE): make vault-init ENV=$(ENV)"; exit 1; }; \
	  test -f $(VAULT_PASSWORD_FILE) || { echo "Missing vault password file $(VAULT_PASSWORD_FILE)"; exit 1; }; \
	  host=$$(python3 -c 'import sys, yaml; print(yaml.safe_load(open(sys.argv[1]))["host"])' \
	    $(CHART)/environments/$(ENV).yaml) || exit 1; \
	  url=https://$$host; \
	  { read -r write; read -r admin; } < <(ansible-vault view --vault-password-file $(VAULT_PASSWORD_FILE) \
	    $(APP_VAULT_FILE) | python3 -c 'import sys, yaml; v = yaml.safe_load(sys.stdin) or {}; \
	    print(v.get("vault_app_api_write_token") or ""); print(v.get("vault_app_api_admin_token") or "")'); \
	fi; \
	API_WRITE_TOKEN="$$write" API_ADMIN_TOKEN="$$admin" python3 scripts/traffic.py --base-url "$$url" \
	  --rate $(RATE) --duration $(DURATION) --write-ratio $(WRITE_RATIO) $(TRAFFIC_ARGS) 2>&1 | tee -i $$log
