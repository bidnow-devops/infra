SHELL := /bin/bash
STACK ?= environments/nonprod
NS ?= staging
C ?= backend
FAKE_DIGEST := sha256:0000000000000000000000000000000000000000000000000000000000000000

.PHONY: fmt lint secrets hooks plan render platform-nonprod platform-prod shell

fmt:
	terraform fmt -recursive terraform/

lint:
	terraform fmt -check -recursive terraform/
	checkov -d terraform/ --framework terraform --compact --quiet --config-file .checkov.yaml
	checkov -d . --framework secrets github_actions --compact --quiet --config-file .checkov.yaml \
	  --skip-path terraform/checkov-env --skip-path node_modules
	yamllint -c .yamllint.yaml .
	shellcheck -x scripts/*.sh scripts/host/*.sh
	actionlint
	for f in helm/values/*/*.yaml; do ns=$$(basename $$(dirname $$f)); \
	  helm lint helm/charts/service -n $$ns -f $$f --set image.repository=x/y --set image.digest=$(FAKE_DIGEST) \
	    --set-string ingress.host=$$ns.1-2-3-4.sslip.io || exit 1; \
	done

# Scan the whole git history for leaked tokens/keys (same check as CI's secret-scan job).
secrets:
	docker run --rm -v "$$PWD:/repo" ghcr.io/gitleaks/gitleaks:v8.30.1 \
	  git /repo --config /repo/.gitleaks.toml --redact --verbose --no-banner

# One-time per clone: block commits that contain secrets before they leave your machine.
hooks:
	pre-commit install
	pre-commit run --all-files

plan:
	cd terraform/$(STACK) && terraform init -backend-config="bucket=$${TF_STATE_BUCKET:?set TF_STATE_BUCKET}" && terraform plan

render:
	helm template $(C) helm/charts/service -n $(NS) -f helm/values/$(NS)/$(C).yaml \
	  --set image.repository=x/y --set image.digest=$(FAKE_DIGEST) --set-string ingress.host=$(NS).1-2-3-4.sslip.io

platform-nonprod:
	scripts/platform-install.sh nonprod

platform-prod:
	scripts/platform-install.sh prod

# Open a root shell on a server through AWS SSM Session Manager (no SSH). make shell STAGE=nonprod
shell:
	aws ssm start-session --target $$(bash -c 'source scripts/lib.sh && server_of $${STAGE:-nonprod}' | cut -f1)
