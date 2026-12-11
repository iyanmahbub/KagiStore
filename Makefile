PROJECT=KagiStore
CORE=KagiStoreCore
ARCHIVE_PATH=build/KagiStore.xcarchive
TEST_ARCHIVE_PATH=build/KagiStore-Test.xcarchive
BUILD_NUMBER ?= $(shell git rev-list --count HEAD)
# 1024pt master brand icon; scripts/generate-icons.sh derives every app icon, favicon,
# and banner from this single source.
ASSET_SOURCE=docs/assets/app-icon.png

.PHONY: setup generate icons rebrand lint core-test core-resolve test ipa test-ipa clean

setup:
	scripts/setup-deps.sh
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
# Resolves the local KagiStoreCore package and its explicit cryptography dependency.
core-resolve:
	swift package --package-path $(CORE) resolve
# Runs the package test suites directly; faster than a full app test on CI.
core-test:
	swift test --package-path $(CORE)
test: generate
	xcodebuild test -project $(PROJECT).xcodeproj -scheme KagiStore -destination 'platform=iOS Simulator,name=iPhone 16' ARCHS=arm64
ipa: generate
	xcodebuild archive -project $(PROJECT).xcodeproj -scheme KagiStore -configuration Dev -archivePath $(ARCHIVE_PATH) CODE_SIGNING_ALLOWED=NO ARCHS=arm64 ONLY_ACTIVE_ARCH=YES
	scripts/package-ipa.sh $(ARCHIVE_PATH) build/KagiStore-Dev.ipa dev
# Produces build/KagiStore-Test.ipa and stamps CFBundleVersion from the current commit count.
test-ipa: generate
	xcodebuild archive -project $(PROJECT).xcodeproj -scheme KagiStore -configuration Test -destination 'generic/platform=iOS' -archivePath $(TEST_ARCHIVE_PATH) CURRENT_PROJECT_VERSION=$(BUILD_NUMBER) CODE_SIGNING_ALLOWED=NO ARCHS=arm64 ONLY_ACTIVE_ARCH=YES
	scripts/package-ipa.sh $(TEST_ARCHIVE_PATH) build/KagiStore-Test.ipa test
clean:
	rm -rf $(PROJECT).xcodeproj build
	swift package --package-path $(CORE) clean
