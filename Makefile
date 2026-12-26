# KagiStore — common developer entry points.
# Targets are explicit about the local tools they require; CI remains an
# independent verification gate.

SHELL := /bin/bash
PYTHON ?= python3
XCODEGEN ?= xcodegen

.PHONY: all generate check hygiene swift-syntax website script-tests test build archive clean help format lint preflight quality

all: quality

help: ## Show available targets
	@grep -E '^[a-zA-Z_-]+:.*?## ' $(MAKEFILE_LIST) | awk 'BEGIN {FS = ":.*?## "}; {printf "  \033[36m%-12s\033[0m %s\n", $$1, $$2}'

generate: ## Regenerate the Xcode project from project.yml
	$(XCODEGEN) generate

check: preflight ## Run repository validation checks

preflight: ## Run static repository checks and script tests
	scripts/preflight.sh

quality: ## Run all local quality gates
	scripts/quality-check.sh

format: ## Check formatting for staged Swift changes
	scripts/format-check.sh --staged

lint: ## Lint staged Swift changes
	scripts/lint.sh --staged

hygiene: ## Repository hygiene rules (layout, markers, website location)
	$(PYTHON) scripts/check_repo.py

swift-syntax: ## Parse every Swift source with the tree-sitter Swift grammar
	@$(PYTHON) scripts/swift_syntax.py --strict

website: ## Build and validate the static site under docs/website
	$(PYTHON) docs/website/build.py
	$(PYTHON) scripts/check_release_metadata.py
	$(PYTHON) scripts/check_site_data.py
	$(PYTHON) scripts/check_website.py

script-tests: ## Unit tests for the repository scripts
	$(PYTHON) -m unittest discover -s scripts/tests -v

test: ## Run package and available simulator tests
	scripts/test.sh

build: generate ## Debug build of the app for the iOS simulator
	xcodebuild build -project KagiStore.xcodeproj -scheme KagiStore \
		-sdk iphonesimulator -destination 'generic/platform=iOS Simulator' \
		CODE_SIGNING_ALLOWED=NO -quiet

archive: generate ## Release archive of the app for devices
	./scripts/build_ipa.sh

clean: ## Remove build products
	rm -rf build DerivedData KagiStore.xcodeproj KagiStoreKit/.build
