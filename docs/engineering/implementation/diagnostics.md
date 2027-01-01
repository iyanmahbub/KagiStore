# Diagnostic logs

KagiStore's diagnostic log is a bounded, redacted record of operational events. The logger is implemented in `AppDiagnosticLogger`; the app exposes it through `DiagnosticLogsView` and its Settings and Profile Hub entry points.

## What is recorded

- Runtime and subsystem events from imports, downloads, network operations, Apple ID and Developer Portal requests, signing, certificates and provisioning.
- A bounded ring of recent entries, persisted atomically so a relaunch can restore the retained window.
- Subsystem classification for the filters **all**, **errors**, **signing**, **Apple ID & Portal**, **imports**, **network**, and **installation**. Installation events (device discovery, pairing and install transports) have their own filter instead of being mixed into general network activity.

## Redaction and export

Sensitive values are redacted before storage. The log screen supports **Copy Full Log** and a plain-text share export. Export is unfiltered by default so a support report does not accidentally omit the event that explains a failure. The logger never treats an unknown category as a reason to hide an entry from the All view.

## Boundaries

The diagnostic log is local operational evidence, not a remote telemetry service. It does not prove that an installation completed, that a device transport is authenticated, or that an Apple service accepted a request. Those states must come from their own explicit operation evidence.

Source implementation:
- `KagiStoreKit/Sources/SystemServices/Logging/AppDiagnosticLogger.swift`
- `KagiStoreKit/Sources/SystemServices/Logging/StoreLog.swift`
- `KagiStore/Features/Settings/Diagnostics/DiagnosticLogStore.swift`
- `KagiStore/Features/Settings/Diagnostics/DiagnosticLogsView.swift`
