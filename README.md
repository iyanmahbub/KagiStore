# KagiStore

A modular iOS foundation for managing app packages, certificates, tweaks, and device-side installation workflows. KagiStore targets iOS 17+ and Swift 6 with complete strict concurrency checking.

## Architecture

- **App and widget targets:** SwiftUI entry points with shared configuration.
- **Design system and features:** Separately organized UI components and feature boundaries.
- **Local Swift packages:** `CoreDomain`, `CoreInfrastructure`, `SigningEngine`, `TweakEngine`, `InstallerEngine`, and `TransferServer` isolate domain and capability boundaries.
- **Configuration:** XcodeGen generates project files; environment-specific settings are maintained in `config/*.xcconfig`.
- **Privacy:** Credentials are intended for local Keychain storage; the architecture excludes analytics and telemetry.

## Requirements

- macOS with Xcode supporting iOS 17 and Swift 6
- XcodeGen and SwiftLint (install with `make setup`)

## Build

```sh
make setup
make generate
make lint
make test
make ipa
```

Generated `.xcodeproj`, `.xcworkspace`, archives, and IPA files are not committed. The CI build workflow is manually triggered; beta and stable release workflows are separate.
