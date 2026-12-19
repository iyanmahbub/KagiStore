# Computer-free install lifecycle

The mandatory pipeline every on-device install follows:

```
Bootstrap → Device Preparation → Transport Readiness → IPA Preparation
          → Signing → Delivery → Installation Verification → Recovery
```

Each stage carries three obligations: a **readiness** gate before the
stage runs, **structured failure** when it cannot, and a **recovery**
path afterwards. This document maps each stage to the folders where
that logic lives today — the mapping is the contract; folder moves
follow progressively and only for real files.

## Stage map

| # | Stage | Folders (today) | Readiness gate | Structured failure | Recovery |
| --- | --- | --- | --- | --- | --- |
| 1 | Bootstrap | `OnDevice/Bootstrap/` (+ `Initialization/`), app root `AppEnvironment`, `Jobs/Recovery/` | App launch, vaults reachable, background execution granted | `StoreError` at startup; redacted logging only | Resume queued jobs on relaunch; re-run initialisation on scene restart |
| 2 | Device Preparation | `OnDevice/DeviceRegistration/`, `OnDevice/PairingFiles/`, `OnDevice/SelfPairing/`, `Devices/Pairing/`, `OnDevice/Anisette/` | Host paired (UDID known), device UDID available, provisioning profile selected, anisette record present | Pairing / registration errors as typed `StoreError`; provisioning mismatch reported per profile | Re-pair or re-register; re-validate pairing files; refresh anisette record |
| 3 | Transport Readiness | `Devices/Communication/`, `OnDevice/Tunnel/`, `Installation/InstallationService` | Tunnel up and reachable; device health (incl. anisette latency) confirmed before any transfer | Unreachable / timeout as typed errors, never silent retries | Reconnect tunnel; cancel in-flight attempt (`Jobs/Cancellation`); re-run stage 2 if pairing broke |
| 4 | IPA Preparation | `IPA/{Archive, Inspection, Preflight, Modification}/`, `Files/Import/`, `Library/` | Preflight passes; intake bounds enforced (size caps, path safety) | Inspection findings surfaced as actionable problems; rejected intake cleaned up | Re-stage from `IncomingImports`; re-run inspection after modification |
| 5 | Signing | `Signing/Orchestration/`, `Signing/Engines/…`, `Signing/Verification/`, `Signing/Diagnostics/`, `Provisioning/` | `SignerSelector` compatibility scan passes; profile covers the bundle identifier | `StoreError.noCompatibleSigner`, sign failures, warnings attached to the result | Controlled fallback lives in `Orchestration`; explicit engine choice overrides automatic; never mask injection failures |
| 6 | Delivery | `Downloads/{Queue, Transfer}/`, `Installation/InstallationService/`, `OnDevice/{LocalServer, LocalHTTPS, WirelessInstallation}/` | Queue scheduled; delivery transport (OTA server or direct install) reachable | Transfer / delivery errors typed and surfaced; cancellation honoured | Resume, retry, or cancel the download job; re-deliver after transport recovers |
| 7 | Installation Verification | `Installation/Diagnostics/`, `IPA/Preflight/`, `Signing/Verification/` | Package structural + entitlement checks green after install | Failure classification surfaced to the user (library status + diagnostics) | Actionable failure output; retry from stage 4/5 without re-bootstrapping |
| 8 | Recovery | `Jobs/{Recovery, Retry, Cancellation}/`, `Installation/Diagnostics/`, library status in app state | Cross-cutting: every failed stage lands here with its typed error | Job failure taxonomy retained (no bare `nil` outcomes) | Resume, retry with backoff, or cancel — always idempotent, never re-running completed work |

## Rules for future work

1. **Readiness before work.** A stage never starts until its gate
   passes; gates are cheap, synchronous where possible, and produce
   typed errors — not optionals.
2. **Failures are values.** Every stage failure is a `StoreError` (or
   a diagnostics classification) with enough context to choose a
   recovery action. No swallowed errors, no bare `throw` of untyped
   values.
3. **Recovery is explicit.** Each stage's recovery path exists in
   `Jobs/` or in the stage's own folder (re-pair, re-stage, re-sign,
   re-deliver). Completed work is never redone — jobs are idempotent
   and cancellable.
4. **Signing stays behind the contract.** Stage 5 resolves signers
   through `SignerSelector` only; delivery and verification never
   reach into `Signing/Engines/` internals (see
   [README.md](README.md) dependency rules).
5. **Folders follow the stages only when real files justify it.**
   No empty stage directories are created to make the diagram look
   tidy.
