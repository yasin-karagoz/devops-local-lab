# DevOps Local Lab
# Run `make help` to see the targets.
#
# LITE=1 makes a smaller lab for 8 GB machines: one node, no monitoring stack.
#   make up LITE=1

SHELL := /bin/bash
.DEFAULT_GOAL := help

export CHECKPOINT_DISABLE := 1

ifeq ($(LITE),1)
export TF_VAR_worker_count := 0
export TF_VAR_install_monitoring := false
endif

TF := terraform
APPLY := apply -auto-approve -input=false
DESTROY := destroy -auto-approve -input=false
CHARTS := $(wildcard charts/*/Chart.yaml) gitops/apps/Chart.yaml
KUBECONFIG_PATH = $(shell $(TF) -chdir=cluster output -raw kubeconfig_path 2>/dev/null)

.PHONY: help
help: ## Show this help
	@grep -hE '^[a-zA-Z_-]+:.*?## ' $(MAKEFILE_LIST) | awk 'BEGIN {FS = ":.*?## "}; {printf "  \033[36m%-16s\033[0m %s\n", $$1, $$2}'

.PHONY: up
up: cluster platform ## Create the cluster and install the platform
	@$(MAKE) --no-print-directory urls

.PHONY: cluster
cluster: ## Create the Kind cluster and local registry
	$(TF) -chdir=cluster init -input=false
	$(TF) -chdir=cluster $(APPLY)

.PHONY: platform
platform: ## Install the platform stack onto the cluster
	$(TF) -chdir=platform init -input=false
	$(TF) -chdir=platform $(APPLY)

.PHONY: down
down: ## Destroy the platform, then the cluster
	-$(TF) -chdir=platform init -input=false >/dev/null && $(TF) -chdir=platform $(DESTROY)
	$(TF) -chdir=cluster init -input=false >/dev/null && $(TF) -chdir=cluster $(DESTROY)

.PHONY: test
test: ## Run the smoke tests against the running lab
	scripts/smoke-test.sh

.PHONY: reset
reset: down up test ## Destroy everything, recreate it and run the smoke tests

.PHONY: status
status: ## Show nodes, Helm releases and URLs
	@KUBECONFIG=$(KUBECONFIG_PATH) kubectl get nodes
	@echo
	@KUBECONFIG=$(KUBECONFIG_PATH) helm list -A
	@echo
	@$(MAKE) --no-print-directory urls

.PHONY: urls
urls: ## Print UI URLs and how to log in
	@echo "Argo CD    https://argocd.localhost      admin / run: make argocd-password"
	@echo "Grafana    https://grafana.localhost     admin / admin"
	@echo "Prometheus https://prometheus.localhost"
	@$(TF) -chdir=platform output -json demo_urls 2>/dev/null | grep -o 'https://[^"]*' | sed 's/^/Demo app   /' || true
	@for f in gitops/channels/*.yaml; do n=$$(basename $$f .yaml); echo "Channel    https://$$n.channels.localhost  ($$(awk '/^version:/ {print $$2}' $$f))"; done
	@echo "Kubeconfig export KUBECONFIG=$(KUBECONFIG_PATH)"
	@if [ "$$($(TF) -chdir=platform output -raw ingress_mode 2>/dev/null)" = "both" ]; then echo "Traefik    same hosts on port 8443 (side by side with ingress-nginx)"; fi

.PHONY: argocd-password
argocd-password: ## Print the initial Argo CD admin password
	@KUBECONFIG=$(KUBECONFIG_PATH) kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d; echo

.PHONY: ca
ca: ## Save the lab root CA to local-ca.crt and show how to trust it
	@KUBECONFIG=$(KUBECONFIG_PATH) kubectl -n cert-manager get secret local-ca-root -o jsonpath='{.data.ca\.crt}' | base64 -d > local-ca.crt
	@echo "Saved local-ca.crt. To trust it on macOS:"
	@echo "  sudo security add-trusted-cert -d -r trustRoot -k /Library/Keychains/System.keychain local-ca.crt"

.PHONY: ingress
ingress: ## Switch ingress controller: make ingress MODE=nginx|both|traefik
	@case "$(MODE)" in nginx|both|traefik) ;; *) echo "Usage: make ingress MODE=nginx|both|traefik"; exit 1 ;; esac
	@echo 'ingress_mode = "$(MODE)"' > platform/ingress-mode.auto.tfvars
	$(TF) -chdir=platform init -input=false >/dev/null
	$(TF) -chdir=platform $(APPLY)
	@echo "Ingress mode is now $(MODE). Run 'make test' to verify."

.PHONY: ingress-inventory
ingress-inventory: ## List Ingresses and flag annotations Traefik does not support
	@KUBECONFIG=$(KUBECONFIG_PATH) scripts/ingress-inventory.sh

.PHONY: lint
lint: ## Check formatting, validate Terraform and lint the charts
	$(TF) fmt -recursive -check -diff
	$(TF) -chdir=cluster init -backend=false -input=false >/dev/null && $(TF) -chdir=cluster validate
	$(TF) -chdir=platform init -backend=false -input=false >/dev/null && $(TF) -chdir=platform validate
	@for chart in $(dir $(CHARTS)); do \
		helm dependency update $$chart >/dev/null && helm lint $$chart || exit 1; \
	done
	bash -n scripts/smoke-test.sh
	bash -n scripts/ingress-inventory.sh
	bash -n scripts/gameday.sh

.PHONY: test-alerts
test-alerts: ## Unit-test the SLO and Argo CD alert rules with promtool
	helm dependency update charts/slo >/dev/null
	helm template slo charts/slo -n monitoring --show-only templates/rules.yaml | yq '.spec' > tests/alerts/rules.generated.yaml
	promtool check rules tests/alerts/rules.generated.yaml
	promtool test rules tests/alerts/slo-test.yaml

.PHONY: gameday
gameday: ## Break the channels with a bad commit, wait for the page, revert (docs/game-day.md)
	scripts/gameday.sh
