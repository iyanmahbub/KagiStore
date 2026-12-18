# KagiStore — common developer entry points.
# Every target here runs on a plain checkout with no extra setup beyond the
# toolchain described in docs/DEVELOPMENT.md.

SHELL := /bin/bash
PYTHON ?= python3
XCODEGEN ?= xcodegen

.PHONY: all generate check hygiene website test build archive hooks clean help

all: check test

help: ## Show available targets
	@grep -E '^[a-zA-Z_-]+:.*?## ' $(MAKEFILE_LIST) | awk 'BEGIN {FS = ":.*?## "}; {printf "  \033[36m%-12s\033[0m %s\n", $$1, $$2}'

generate: ## Regenerate the Xcode project from project.yml
	$(XCODEGEN) generate

check: hygiene website script-tests ## Run every repository validation step

hygiene: ## Repository hygiene rules (layout, markers, website location)
	$(PYTHON) scripts/check_repo.py

website: ## Validate the static site under docs/website
	$(PYTHON) scripts/check_website.py

script-tests: ## Unit tests for the repository scripts
	$(PYTHON) -m unittest discover -s scripts/tests -v

test: ## Run the KagiStoreKit unit tests
	swift test --package-path KagiStoreKit

build: generate ## Debug build of the app for the iOS simulator
	xcodebuild build -project KagiStore.xcodeproj -scheme KagiStore \
		-sdk iphonesimulator -destination 'generic/platform=iOS Simulator' \
		CODE_SIGNING_ALLOWED=NO -quiet

archive: generate ## Release archive of the app for devices
	./scripts/build_ipa.sh

hooks: ## Install the repository's git hooks for this checkout
	git config core.hooksPath .githooks

clean: ## Remove build products
	rm -rf build DerivedData KagiStore.xcodeproj KagiStoreKit/.build
