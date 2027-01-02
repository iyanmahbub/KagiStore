# Phase 8 — Device & Developer Tools: implementation evidence

Date: 2026-12-31  
Branch: `arena/a12cfe26-kagistore`

## Existing implementation retained

The Phase 8 audit found substantial device and developer tooling already present. This phase extends the existing diagnostics and device models rather than introducing a parallel device stack.

- **Device Center:** stored pairing records, device registry, pairing-record health, explicit connection-readiness assessment, Apple development-device registration through the App Store Connect Devices API, and installation/download history.
- **Device diagnostics:** public Foundation/POSIX runtime facts, app version and bundle identifier, source/library/signing/account counts, local install-server status, and links to redacted operation logs.
- **Device capability policy:** discovery, identity verification, stored pairing credentials, transport, authenticated session, authorization and negotiated install capability remain separate evidence states. Discovery or an imported record cannot imply an authenticated device.
- **Device app inventory:** listing results preserve device identity, timestamp and completeness; unavailable listings are not converted into an empty installed-app list. Reconciliation consumes only accepted complete evidence.
- **Pairing and transport diagnostics:** existing pairing-record audit, peer trust pin, session bootstrap, route authorization, install recovery journal, and fail-closed device operations remain the authoritative device-security boundaries.
- **Developer tooling:** IPA inspection, signing and certificate diagnostics, package/manifest inspection, URL Scheme Lab, App Intents review, local GPX preview, JIT state model and LiveContainer handoff inventory are exposed through the Tools hub.
- **JIT boundary:** the session engine and script registry model attach, timeout, keep-alive and cancellation states. The JIT app screen marks attachment as unavailable and no longer offers a nonfunctional Enable action while no debugger-attach transport is connected. It does not claim that pairing alone grants JIT or that a debugger attach succeeded without a verified transport event.
- **JIT script runner hardening:** script source is capped at 64 KiB; app metadata is bounded; log output is limited to 200 lines of 2,048 characters; launch requests are single-use and validate argument count/length and environment keys/values. The runner only returns launch metadata and diagnostic logs—it does not execute remote processes or attach a debugger. Runtime execution-time interruption is not available through the current high-level JavaScriptCore wrapper, so scripts remain a trusted local diagnostic feature rather than an untrusted-code sandbox.
- **JIT retry state correction:** retryable attach failures (unsupported mode, attach timeout, debugger refusal) can now return to preparation for another mode; non-retryable failures such as an expired keep-alive remain terminal. Regression tests cover both paths.

## Expanded on-device self-test coverage

- Added direct-install capability gate checks: discovery and stored credentials cannot produce a ready state; transport configuration, peer verification, authenticated session, device authorization and negotiated install capability remain separate requirements.
- Added a registry evidence check proving a stored device record starts without observed connection history or capabilities.
- Added LiveContainer handoff checks for the selected container URL scheme and HTTPS-only remote archive handoff; plain HTTP is refused.
- Added source-contract checks for these self-test cases. The suite remains an on-device self-test and has not been executed in this environment.

## Developer-tool discoverability correction

- Added the existing on-device Self-Test runner to the Tools hub so subsystem checks can be launched from the developer-tools surface as well as Settings.
- Corrected the JIT tile subtitle: it now says “Review JIT readiness and diagnostics” rather than implying that the unavailable debugger transport can enable JIT.
- Added an in-app warning that JavaScriptCore scripts must be trusted because the current wrapper cannot forcibly interrupt an indefinitely running script.
- Added a source-contract regression check for both navigation wiring and truthful JIT wording.

## New implementation — privacy-safe developer support report

Added `KagiStoreKit/Sources/Devices/Diagnostics/DeveloperSupportReport.swift` and integrated it into `DeviceDiagnosticsView`.

- Exports a versioned JSON report containing public device/runtime facts, app version/bundle identifier and diagnostic lines already held by the redacted diagnostic logger.
- Applies a second secret-key/value redaction pass before export.
- Keeps only the newest 200 diagnostic lines and bounds each line to 2,048 characters.
- Removes control characters from text fields and caps the encoded report at 1 MiB. Oversized output is refused instead of producing a partial JSON document.
- Does not accept or serialize device UDIDs, serial numbers, pairing records, private keys, Apple account credentials, or filesystem paths.
- The Diagnostics screen creates the file on explicit user action and offers the resulting JSON through the iOS Share Sheet. The UI asks the user to review the report before sharing.

Added `KagiStoreKit/Tests/Devices/DeveloperSupportReportTests.swift` covering schema encoding, secret redaction, newest-line retention, control-character removal and line-size bounds. These tests are authored, not executed.

## Deliberate capability boundaries

- iOS sandbox restrictions prevent general enumeration of other apps' private containers, arbitrary process inspection, and access to hardware serial/UDID through the public APIs used here.
- JIT availability depends on a supported host/debugger transport and device state. The current JIT UI must not be read as proof of a live attach or a KagiStore-controlled JIT grant.
- Device app listing and direct installation remain gated by an authenticated, identity-bound device session and negotiated capabilities. Pairing data, discovery, or an active VPN alone is insufficient.
- Developer Portal operations remain subject to Apple's live authentication, team permissions, entitlement availability and remote service behavior.
- The support report is a convenience for troubleshooting, not a signed attestation or a substitute for inspecting the exported file before sharing.

## Validation boundary

- Source inspection confirms the existing Device Center, diagnostics, device capability model, app-listing provenance, JIT and developer-tool entry points.
- The support report implementation and regression-test source are present on this branch.
- Swift compilation, XCTest, Python tests, GitHub Actions, live Apple Developer Portal calls and physical-device validation have not been run in this remote GitHub-only implementation session. Tests are authored, not reported as passing.
