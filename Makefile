PROJECT=KagiStore
CORE=KagiStoreCore
ARCHIVE_PATH=build/KagiStore.xcarchive
BUILD_CHANNEL ?= Test
CHANNEL_ARCHIVE_PATH=build/KagiStore-$(BUILD_CHANNEL).xcarchive
BUILD_NUMBER ?= $(shell git rev-list --count HEAD)
SIMULATOR_DERIVED_DATA ?= build/MakeSimulatorDerivedData
# 1024pt master brand icon; scripts/generate-icons.sh derives every app icon, favicon,
# and banner from this single source.
ASSET_SOURCE=docs/assets/app-icon.png

.PHONY: setup hooks generate icons rebrand lint changelog core-test core-resolve test ipa test-ipa channel-ipa clean

setup:
	scripts/setup-deps.sh
hooks:
	git config core.hooksPath .githooks
generate:
	xcodegen generate --spec project.yml
icons: $(ASSET_SOURCE)
	ASSET_SOURCE=$(ASSET_SOURCE) scripts/generate-icons.sh
# Zero-trace rebrand: make rebrand NAME=NewApp USER=newuser AUTHOR="New Author" \
#   BUNDLE_PREFIX=com.newuser [ICON=/path/to/icon.png]
rebrand:
	NAME="$(NAME)" USER="$(USER)" AUTHOR="$(AUTHOR)" BUNDLE_PREFIX="$(BUNDLE_PREFIX)" \
	ICON="$(ICON)" bash scripts/rebrand.sh
lint:
	swiftlint lint --strict
changelog:
	python3 scripts/generate-changelog.py
# Resolves all package inputs before compiling (the package uses checked-in local XCFrameworks).
core-resolve:
	swift package --package-path $(CORE) resolve
# Runs a bounded parallel package test suite; signing certificates and Vendor/ assets are not needed.
core-test: core-resolve
	swift test --package-path $(CORE) --parallel --num-workers 2 --jobs 2
test: generate
	scripts/ci-simulator-test.sh "$(SIMULATOR_DERIVED_DATA)"
ipa: generate
	xcodebuild archive -project $(PROJECT).xcodeproj -scheme KagiStore -configuration Dev -destination 'generic/platform=iOS' -archivePath $(ARCHIVE_PATH) -jobs 2 CURRENT_PROJECT_VERSION="$(BUILD_NUMBER)" CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGNING_IDENTITY="" ARCHS=arm64 ONLY_ACTIVE_ARCH=YES
	scripts/package-ipa.sh $(ARCHIVE_PATH) build/KagiStore-Dev.ipa dev
# Produces build/KagiStore-<Channel>.ipa and stamps CFBundleVersion from the current commit count.
channel-ipa: generate
	@set -eu; \
	case "$(BUILD_CHANNEL)" in \
		Test) configuration=Test; package_channel=test ;; \
		Dev) configuration=Dev; package_channel=dev ;; \
		Beta) configuration=Beta; package_channel=beta ;; \
		Nightly) configuration=Dev; package_channel=nightly ;; \
		RC) configuration=RC; package_channel=rc ;; \
		Stable) configuration=Release; package_channel=stable ;; \
		*) echo "Unsupported BUILD_CHANNEL: $(BUILD_CHANNEL)" >&2; exit 2 ;; \
	esac; \
	xcodebuild archive -project $(PROJECT).xcodeproj -scheme KagiStore -configuration "$$configuration" -destination 'generic/platform=iOS' -archivePath "$(CHANNEL_ARCHIVE_PATH)" -jobs 2 CURRENT_PROJECT_VERSION="$(BUILD_NUMBER)" CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGNING_IDENTITY="" ARCHS=arm64 ONLY_ACTIVE_ARCH=YES; \
	scripts/package-ipa.sh "$(CHANNEL_ARCHIVE_PATH)" "build/KagiStore-$(BUILD_CHANNEL).ipa" "$$package_channel"
test-ipa: BUILD_CHANNEL=Test
test-ipa: channel-ipa
clean:
	rm -rf $(PROJECT).xcodeproj build
	swift package --package-path $(CORE) clean
