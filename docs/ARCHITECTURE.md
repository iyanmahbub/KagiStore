# Architecture

KagiStore is an iOS 17+ Swift 6 application. XcodeGen generates the Xcode project from `project.yml`; build settings live in `config/`. Reusable logic lives in the local `KagiStoreCore` Swift package. The app, widget, and share targets consume only the package products they need.

```
KagiStore/
├── KagiStoreCore/             # SwiftPM package (Swift 6 strict concurrency)
│   ├── Dependencies/           # Local build inputs
│   ├── Legal/                  # Preserved component license materials
│   ├── Sources/
│   │   ├── KagiFoundation/     # Errors, shared protocols, signing vocabulary
│   │   ├── CZstd/              # C shim over zstd decompression
│   │   ├── Archives/           # ZIP/IPA reading and writing
│   │   ├── Storage/            # SwiftData, Keychain vault, configuration, logging
│   │   ├── MachO/              # Mach-O parsing, tweak extraction, virtual sandbox
│   │   ├── Standard/           # Compatibility signing backend
│   │   ├── Native/             # Apple ID provisioning and Apple-platform primitives
│   │   └── Core/               # In-house signing boundary
│   └── Tests/                  # Package unit and integration tests
├── KagiStore/                  # App target and platform composition
│   ├── App/                    # Entry point, AppContainer, routing, services, intents
│   ├── DesignSystem/           # Presentation tokens and reusable visual components
│   └── Features/               # Passive product screens grouped by domain
├── KagiStoreWidgets/           # Widget and Live Activity extension
├── KagiStoreShare/             # Share extension
└── KagiStoreTests/             # App-level unit and UI tests
```

## Package layers

Dependencies flow in one direction only:

| Target | Depends on |
| --- | --- |
| `KagiFoundation` | — |
| `CZstd` | — |
| `CCompression` | — |
| `KagiStoreArchives` (product `Archives`) | `KagiFoundation`, `CCompression` |
| `Storage` | `KagiFoundation` |
| `KagiStoreMachO` | `KagiStoreArchives`, `CZstd`, `KagiFoundation`, `Storage` |
| `CNativeSigner` | Apple CommonCrypto, Security, Mach, and dyld system APIs |
| `Signing` | `KagiStoreArchives`, `KagiStoreMachO`, `KagiFoundation`, `Storage`, Standard and Native signing components |
| `KagiStoreNetwork` | `KagiStoreArchives`, `KagiStoreMachO`, `Signing`, `KagiFoundation`, `Storage` |
| `CoreSigner` | `KagiFoundation`, `Signing`, `KagiStoreArchives`, `Storage` |

`KagiStoreArchives` lets both `KagiStoreMachO` and `Signing` build archives without a dependency cycle: signing embeds tweak payloads, while archive extraction also needs to inspect Mach-O files. Everything above `Storage` is UI-free and testable with `swift test --package-path KagiStoreCore`.

## UI boundaries and redesign contracts

`KagiStoreCore/` owns business rules and the implementation of signing, pairing, archive streaming, networking, and storage. The app target is the composition boundary: it wires Core services to iOS lifecycle and framework APIs, owns routing state, and translates user actions into service calls. Keep feature policy and heavy work out of SwiftUI. `KagiStore/Features/` renders state and forwards input; `KagiStore/DesignSystem/` owns reusable presentation components and tokens, not product workflows. A view must never read an IPA or other large file into memory with `Data(contentsOf:)`.

Treat UI behavior as a compatibility surface. Before a visual redesign, record and preserve every existing `AppRoute` case and its current `TabRouter` / `StoreURLRoute` equivalents, deep-link URL-scheme handlers, action closures, `.accessibilityIdentifier` values, keyboard shortcuts, and `.interactiveDismissDisabled` protections during active signing or installation. A layout change is not permission to remove or silently reroute an interaction. Extend UI tests when those contracts change.

Every feature screen has explicit Loading, Loaded, Empty, and Error behavior. Use `ToastBannerView` for transient, non-blocking feedback. Requests for modal presentation go through the shared FIFO queue so one sheet or confirmation cannot silently replace another. Use DesignSystem tokens for color, spacing, surface elevation, and contrast; check contrast in increased-contrast settings, and prefer adaptive `.presentationDetents` and `ViewThatFits` layouts to fixed-size assumptions.

## Branding and license invariants

`AppConfiguration` is the runtime identity boundary. Resolve display name, URL scheme, Keychain access-group/service names, and exported configuration filenames from it and the active build configuration. If a value is not available, extend `AppConfiguration` and its tests instead of adding another hard-coded brand string. `make rebrand` must update the full build identity and pass its residual-reference audit.

Production implementation must not add third-party app names, upstream author headers, verbose narrative comments, or `print()` diagnostics. Use concise technical comments, `// MARK:` where it helps navigation, and `DiagnosticLogger` for operational events; diagnostic exports redact PII and tokens. Preserve GPL-3.0 compatibility and keep `LICENSE`, `NOTICE`, module license material, and in-app legal notices accurate as dependencies change.

## App ID inventory, certificate exchange, and tunnel upload

`AppleIDAppIDInventory` is the deterministic inventory layer: portal records retain their exact expiration dates, are assigned to the longest matching installed bundle identifier (including nested extensions), and sort by soonest expiry. The account model stores the last successful inventory snapshot so the Certificates view can render it offline. The weekly quota remains a separate ten-new-ID limit.

PKCS#12 exchange is re-encrypted with OpenSSL PBES2/AES-256 and SHA-256 integrity settings before writing a configuration-derived export filename. Display names, URL schemes, Keychain service/access-group namespaces, and exported configuration filenames must resolve from `AppConfiguration` and the active build identity; when a value is not exposed there yet, extend that configuration boundary rather than adding a literal in a feature. The password-bearing route passes archive bytes and password directly to the import sheet without persisting the password outside the secure vault after acceptance. A 503 from Apple starts a ten-minute endpoint cooldown exposed by the shared circuit breaker and rendered as a live countdown.

For sufficiently large remote-pairing uploads, four independent AFC service connections open separate file handles and seek to non-overlapping ranges. Each connection owns its packet sequence, avoiding response interleaving; classic Lockdown retains the serialized implementation.

## Signing engines

Settings exposes Auto, Core, Native, and Standard. `Native` supports Free Apple ID authentication, device registration, and development-profile provisioning. Its Anisette v3 generator requests machine headers and provisioning state from a configured Anisette service, and its Apple authentication flow uses GrandSlam SRP-6a. The resulting application signature is produced by the shared Zsign-backed certificate signer. `Standard` uses that Zsign backend with an imported `.p12` identity and `.mobileprovision` profile.

A Free Apple ID sign-in uses one Anisette v3 snapshot per login session. The snapshot holds `X-Apple-I-MD`, `X-Apple-I-MD-M`, `X-Apple-I-MD-RINFO`, `X-Apple-I-MD-LU`, `X-Mme-Device-Id`, and the server's own `X-Mme-Client-Info` and `User-Agent`. Every GrandSlam, app-token, and developer-portal request replays it unchanged, so Apple sees one consistent device. `AnisetteSnapshotCache` keeps a snapshot for 25 seconds per server URL so back-to-back operations never fetch twice, lets only one caller per server generate at a time, and drops it when Apple or the server rejects the machine headers. One generation is two requests to the server, its client info and then its machine headers, and the diagnostics log names each of them. GrandSlam failures keep Apple's exact `ec` code and `em` message; a rejected Xcode developer token also logs the response's field names (never their values) and ends the surfaced error with `(Apple code <ec>: <em or reason>)`. The encrypted token envelope is opened with the session's `sk`; its three header bytes are authenticated, not interpreted. Only machine-header and endpoint failures (for example `-80045`, `-80046`, `-45061`, or an unclassified server rejection) move on to the next Anisette server; wrong passwords, wrong codes, locked accounts, and rate limits are shown immediately. After two-factor verification the session is re-established once on the same snapshot and falls back to the verified challenge session, so the user is never asked for a second code. Exporting a certificate as `.p12` requires Face ID, Touch ID, or the device passcode.

`CoreCodeSigner` is the highest-priority certificate coordinator in Auto. It performs a live OCSP check, signs inside a unique transaction directory, verifies CodeResources SHA-256 entries and Mach-O CodeDirectory page/special-slot hashes, then publishes the IPA only after verification succeeds. The existing Standard implementation remains the cryptographic signing backend. `CodeResourcesHasher` supplies bounded concurrent file hashing, and `DEREntitlementEncoder` produces deterministic DER entitlement bytes at slot -7 alongside XML at slot -5 from one resolved plist. The DER encoder is a pure Swift codec; the existing signer backend has not yet been changed to insert that payload into a Mach-O signature. Auto attempts Core, then Native, then Standard when each engine has a compatible saved identity and fallback is enabled; engine transitions are recorded in diagnostics.

The Library exposes a direct Sign & Install action while retaining the customization sheet. Installation first attempts the AFC pairing tunnel when a classic pairing record is available; tunnel errors or missing pairing route to a retained local HTTPS server and `itms-services://` handoff. After the handoff, the sheet offers a best-effort Open App action using the target bundle identifier as a URL scheme; apps without a registered scheme cannot be launched through that public API.

The Native C core uses Apple CommonCrypto and Security APIs for SHA-256 and detached CMS operations, inspects Mach-O and ZIP/ZIP64 data, and provides `CNativeHookRuntime` imported-symbol rebinding for the current process and images loaded later by dyld. No external hooking framework is vendored. Separately, selected tweak injection can add an app-local ElleKit-compatible loader; this is not system-wide hooking.

Separately licensed component materials are retained under `KagiStoreCore/Legal/`, outside the Swift source tree. They remain part of the repository for license compliance.

## Certificate revocation checks

`OCSPRevocationChecker` prefers the responder URL embedded in a certificate and uses issuer-specific Apple Worldwide Developer Relations responders as a fallback. It verifies the signed BasicOCSPResponse and matches the response CertID to the leaf serial and issuer before returning `valid`, `revoked`, or `unknown`; malformed, unavailable, or unverified responses remain `checkFailed` rather than being treated as valid.

## Device pairing and AFC

Classic Lockdown pairing (`.plist` / `.mobiledevicepairing`) over the local `10.7.1.1` tunnel is supported. `StartService` responses are checked for `EnableServiceSSL`; service connections requiring SSL present the pairing record's host identity and validate against its root certificate. AFC is a binary protocol, not a Lockdown plist stream: `AFCPacketCodec` writes the `CFA6LPAA` magic and the four UInt64 little-endian header fields (`entire_length`, `this_length`, `packet_num`, and `operation`) in the 40-byte header. File staging uses bounded chunks, and installation/profile renewal use `installation_proxy` and TLS-aware `com.apple.misagent` services respectively.

Remote Pairing records are handled by a separate transport: the client frames control messages, verifies the stored signing identity, requests an encrypted listener, negotiates TLS-PSK/CDTunnel, discovers device service ports, then opens independent RSD-checked channels for AFC, `com.apple.mobile.installation_proxy.shim.remote`, and `com.apple.misagent.shim.remote`. The installer selects the transport from the pairing format and target OS version; it never interprets a Remote Pairing record as classic Lockdown credentials. The Pairing card reports parsed identity metadata and can run a live session diagnostic. Self-test validates the parser, selector, and framing locally; it does not claim hardware-level tunnel certification.

The local loopback responder implements the Noise_IKpsk2 handshake and ChaCha20-Poly1305 transport for one secure-storage-persisted peer. Its UDP listener binds specifically to `127.0.0.1:51820`; authenticated IPv4 packets to `10.7.1.1` are returned with source/destination addresses swapped. It does not proxy arbitrary IP destinations or expose the listener to the LAN. Generated profiles share the matching keypair: the standard profile routes only `10.7.1.1/32`, while the YAML profile routes `10.7.0.0/16` using both `route-address` and `inet4-route-address`, with `tun.loopback-address` set to the device endpoint. Toolbox and Settings derive `<AppBrand>-Loopback.conf` and `<AppBrand>-Loopback.yaml` from central app configuration. Port-binding errors are shown to the user. iOS grants only finite background execution; the app requests a background task and stops the server on expiration, so keep it foregrounded during use. Protocol tests do not certify behavior on every device or iOS release.

UDID enrollment through the on-device HTTPS Profile Service requires installing the KagiStore local root CA trust profile and explicitly enabling Full Trust at Settings → General → About → Certificate Trust Settings before installing the UDID enrollment profile. `docs/website/udid.html` is a static query/manual handoff helper only. GitHub Pages does not provide a server-side handler for Apple's Profile Service POST, so it cannot serve as a zero-certificate automatic enrollment callback.

## Reliability requirements

Signing preflight is a hard gate, not a UI suggestion. Validate each `Payload/*.app/Info.plist`, required `arm64` executable slices, `MinimumOSVersion`, and the selected profile’s device/UDID and entitlement intersections before signing. During optimization, remove stale `_CodeSignature` directories and unsupported app extensions or simulator-only slices; test that the result remains a valid device IPA. Streaming ZIP64 extraction strips setuid/setgid bits and rejects unsafe paths while preserving only ordinary permission bits needed by the app.

Large IPA reads and writes use bounded `FileHandle` streaming or memory mapping, never unbounded whole-archive loads. Close descriptors with `defer`, stage writes beside their destination, and use `replaceItemAt` for atomic replacement where supported. Signing and exports that may outlive foreground execution request a background task and stop safely when the system expires it. Startup should recognize a crash loop and offer Safe Mode with optional feature startup disabled; recovery must not clear Keychain certificates, credentials, or pairing records.

All device-tunnel operations share a single session coordinator. Before an operation, check the peer and tunnel state; ping and rebind when the session is stale, and serialize work that shares a device connection. Catalog HTTP uses `ETag` / conditional requests. Large downloads use `URLSessionDownloadTask`, persist resume data across relaunches, and discard stale or invalid resume state safely. Use `NWListener` with Bonjour/mDNS for local discovery only where required, and keep discovery failure distinct from pairing or transport failure. These are required design constraints for new and changed paths; do not describe an unimplemented path as supported.

Core APIs expose actionable typed errors conforming to `LocalizedError`; callers should preserve the underlying cause without leaking credentials. `KagiStoreCore/` must not add force unwraps or `try!`. Tests use local fixtures, injectable transports, and an injected `Clock` or date provider for deterministic expiry and retry behavior; they must not rely on live Apple services or timing sleeps.

## Feature domains

`KagiStore/Features/` holds twelve domains, each with the subfolders it needs:

| Domain | Contents |
| --- | --- |
| `Home` | Dashboard, onboarding, health banner |
| `Discover` | Storefront, featured carousel, app detail |
| `Games` | Pairing records, JIT sessions, app-container handoff |
| `Search` | Cross-corpus search over catalog, library, tweak vault; Spotlight handoff |
| `Sources` | Repository management, combined news, refresh pipeline |
| `Library` | Signing, batch clone creation, pausable imports, Auto Sign rules, isolated virtual-container profiles, expiry badges |
| `Downloads` | Transfer queue with speed/ETA, Live Activity mirroring, and the floating progress capsule |
| `Updates` | Version comparison, skip/hold policy, batch updates |
| `Studio` | Tweak vault, IPA modifier, binary inspector, local GPX route preview |
| `Files` | LAN transfer, local HTTPS manifest/certificate tooling, storage maintenance |
| `Certificates` | Accounts, profile-authorized entitlements, extensions, connectivity, health, device-owner-gated `.p12` export |
| `Settings` | Adaptive accent/icon presets, about, automation, backup, diagnostics, security, signing |

Feature folders contain no README files; this guide and `CONTRIBUTING.md` are the reference. The root shell exposes five primary tabs: `Discover`, `Library`, `Home`, `Certificates`, and `Search`. Settings and Downloads are app-wide presentations, while other domains remain reachable from their owning screens and Settings. Spotlight stores only app names, bundle identifiers, versions, and origin labels, then routes an activity into Library-scoped Search.

`AppTheme.Preset` owns the persisted accent-to-icon mapping. Theme colors drive the shell tint, and Xcode's alternate-app-icon asset sets pair the non-default presets with KagiStore artwork. The default Store Blue preset keeps the bundled primary icon; selecting a different preset updates the alternate icon only when the sync preference is enabled. Existing `accentColor` settings are migrated to the closest named preset.

## Profile and file workflows

`VirtualContainerProfileStore` persists profile metadata under Application Support. The default profile resolves to the legacy `Documents/VirtualSandbox` directory to preserve existing guests; additional profiles use UUID-named roots below `VirtualSandbox/Profiles/`. Each profile also has a distinct Keychain service namespace, so its cleanup cannot delete the app's primary credentials. The UI routes guest imports, removals, and launch requests through the selected profile's `AppContainerRuntime`.

`AppCloner` validates a 1–20 batch plan, stages every IPA under a temporary output directory, and moves results into place only after all clones succeed. Existing output files are never overwritten; generated archives are unsigned and must be signed before install. `GPXRouteSimulator` parses local GPX coordinates and interpolates by route distance for an in-app MapKit preview; it does not inject Core Location updates or spoof the device location.

## Import and signing automation

`ChunkedFileImportSession` (Storage) copies a picked file into app storage in 1 MiB chunks through file coordination, so a Library import can pause, resume, and cancel. A resumed copy restarts from zero when the source changed, and a cancelled copy removes its partial file. Picked and Share-extension IPA/TIPA files are copied under security scope directly into `Documents/Library/IPAs/`; WebDAV uploads use the same durable folder and an atomic temporary-file promotion. `StoredLibraryApp` persists relative archive paths and resolves them under the current Documents directory, while optional absolute URL properties remain for legacy database rows and non-container references. Folders and tweak bundles are not regular files, so the app copies those whole with `SecurityScopedFileCopier`. File-provider coordination failures retain the underlying domain/code and POSIX errno in their import diagnostics. Streaming IPA extraction preserves ordinary read/write/execute permission bits (including read-only files), strips setuid/setgid/sticky bits, and reports filesystem errors when archive permissions cannot be applied.

`SigningAutomationRules` reads four toggles from `UserDefaults`, all off by default: Auto Sign, Install After Signing, Delete After Signing, and Delete After Installing. `SigningAutomationPlanner` turns them into ordered actions for three stages: imported, signed, and installed. Auto Sign is skipped for FairPlay-encrypted archives and when no usable certificate or Free Apple ID exists. `AppContainer+SigningAutomation` runs the actions with the same saved defaults the Signing sheet starts from, and one `MainActorSerialGate` keeps jobs from overlapping, so imports sign one at a time. `ImportedArchiveLedger` records every archive the rules have seen. A file that outlives its deleted Library entry is therefore never signed twice, and switching Auto Sign on never signs older imports.

Deletion is limited by `ArchiveCleanupPolicy`. Only files strictly inside the imported-archives, signed-archives, and finished-downloads directories can be removed; the last one comes from `DownloadManager.finishedDownloadsDirectory`. Sibling-prefix lookalikes, `..` escapes, and symbolic links that leave an owned directory are rejected, so a file picked from Files is never deleted. Delete After Signing removes the unsigned archive and folds the signed result into that Library entry with `StoredLibraryApp.adoptSignedResult(of:)`. Delete After Installing removes the signed archive and clears the entry's `archiveURL`. With both rules on, no archive is left to renew from, so background renewal cannot re-sign the app and Settings warns about it. Otherwise `LibraryRenewalSource` picks the archive that renewal re-signs: the pristine source when it still exists, or else the previous signed archive, which already contains its tweaks and clone suffix.

New archives enter the rules when they are added to the Library. File imports run immediately. Finished downloads and Share-sheet files are picked up when the Library screen is shown. The floating progress capsule follows an install through its Downloading, Signing, and Installing steps.

## Concurrency

All package targets compile with Swift 6 language mode and strict concurrency checking. UI state is `@MainActor @Observable`; long-lived services (vault, backup, signing batches, JIT) are actors, and value types crossing isolation boundaries are `Sendable`.

## Automation and release integrity

Repository automation uses the consolidated `kagistore-ci.yml` workflow for lint, package tests, the unsigned IPA build, and optional simulator tests, and `pr-automation.yml` for approved PR and Dependabot merges. `core-test` and `build-ipa` remain automatic on pushes and pull requests. `simulator-test` is manual-only: it can run only for `workflow_dispatch`, when `inputs.skip_tests != true`, and when `inputs.action_mode` is `full-pipeline` or `test-only`. Do not manually dispatch or wait for GitHub Actions CI runs; normal push-triggered checks can complete independently. Do not add `[skip ci]`. Release workflows retain their independent guarded build and publication paths.

The five build identities are Test (`.test`), Dev (`.dev`), Beta/Nightly (`.beta` or `.dev`), RC (`.rc`), and Stable (the production bundle identifier). `stable-release.yml` accepts versioned `vMAJOR.MINOR.PATCH` tags only when the tagged commit is reachable from `main`; merging the release candidate into `main` before tagging is therefore required. The stable workflow packages and tests the IPA, publishes feed/checksum/OTA assets, and overlays those generated records on the website from `main`. `nightly-beta.yml` publishes Beta, RC, Nightly, or Dev prereleases from matching tags or guarded full-pipeline manual runs; all branch pushes are acknowledged without publication. Test and non-release Dev artifacts are retained as workflow artifacts; Stable is the only release marked latest.

`scripts/generate-changelog.sh` creates artwork-led release notes with changes, package metadata, and the IPA SHA-256. `scripts/update-repo.sh` streams the IPA through SHA-256, emits `SHA256SUMS.txt` and an OTA plist, mirrors the notes under the website release directory, and refreshes `app-repo.json` and the rolling `checksums.json` channel history. History merges the checked-in seed with up to 30 recent release manifests, de-duplicates by tag and IPA name, and retains the newest 30 entries. Releases attach the IPA, checksums, release notes, OTA plist, feed, and checksum manifest. When Pages is enabled, release jobs overlay the generated feed, notes, and manifests onto the current website; release publication succeeds independently when Pages is disabled.

The Updates screen selects Stable, Beta/RC, or Nightly/Dev. It shows the selected release notes and SHA-256 before download, streams the IPA to a temporary file, checks its advertised size and SHA-256, and only then opens the HTTPS OTA manifest. `docs/website/verify-ipa.html` and `assets/verify-ipa.js` independently hash user-selected IPAs locally in the browser and compare them with published records; package bytes are not uploaded by the verifier.
