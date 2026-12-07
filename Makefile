PROJECT=KagiStore
ARCHIVE_PATH=build/KagiStore.xcarchive

.PHONY: setup generate icons rebrand lint test ipa
setup:
	scripts/setup-deps.sh
generate:
	xcodegen generate --spec project.yml
icons:
	scripts/generate-icons.sh
rebrand:
	bash scripts/rebrand.sh
lint:
	swiftlint lint --strict
test: generate
	xcodebuild test -project $(PROJECT).xcodeproj -scheme KagiStore -destination 'platform=iOS Simulator,name=iPhone 16' ARCHS=arm64
ipa: generate
	xcodebuild archive -project $(PROJECT).xcodeproj -scheme KagiStore -configuration Dev -archivePath $(ARCHIVE_PATH) CODE_SIGNING_ALLOWED=NO ARCHS=arm64
	scripts/package-ipa.sh $(ARCHIVE_PATH) build/KagiStore-Dev.ipa
