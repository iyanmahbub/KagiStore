# KagiStore

KagiStore is an on-device iOS storefront for browsing source feeds, managing a local app library, signing packages with user-controlled credentials, and installing them on device.

## Requirements

- iOS 17 or later
- Xcode with Swift 6 support
- `xcodegen` for project generation

## Build and test

```sh
make generate
make build
make test
make check
```

Build configurations are Dev, Beta, and Release. App display name, bundle identifiers, application group, URL scheme, repository URLs, and release filename are defined in `config/branding.json`; run `python3 scripts/rebrand.py` to regenerate shared settings and Swift headers.

## Architecture

- `KagiStore/` contains SwiftUI screens, app state, and composition.
- `KagiStoreKit/` contains reusable domain logic and platform services.
- `Extensions/` contains Share and Widget extensions; App Intents are part of the app target.
- `KagiStoreTests/`, `KagiStoreUITests/`, and `KagiStoreKit/Tests/` contain test suites.

The app composes services in `AppEnvironment`. The package does not import UI frameworks. Installation, signing, and downloads use their existing queues and service boundaries.

## Product and security

The app supports source feeds, package import, local signing, device installation, backups, certificates, widgets, and Shortcuts actions. Apple ID authentication requires a relay configured by the user. Signing and certificate secrets are stored in Keychain. Package extraction and file transfers validate paths and integrity before use.

See [the website](docs/website/index.html), [development instructions](docs/DEVELOPMENT.md), [architecture](docs/ARCHITECTURE.md), [signing](docs/SIGNING.md), and [security](SECURITY.md).

## License

GNU General Public License v3.0. See [LICENSE](LICENSE). KagiStore is not affiliated with Apple Inc.
