# Phase 3 — Unified Signing Engine: reference evidence and implementation map

This record covers the 14 KagiStore signing reference repositories previously selected by the project. Their workflows and engineering lessons inform KagiStore's own design; no third-party implementation code is copied or adapted. The implementation remains KagiStore-owned and uses Apple platform APIs and independently authored code.

## Reference snapshots

The SHAs below are the recorded repository tree snapshots used by the earlier source-evidence pass. They are retained so the review can be reproduced against the same source state.

| Reference | Tree SHA | Phase 3 review focus |
| --- | --- | --- |
| BariStore | `068828d45fb95052b9afba6e83bc3da55b6a2e5e` | Bundle staging, certificate/private-key association, code-signing orchestration, ZIP output and signing tests. |
| SideInstaller | `2a805e1c0082d5e759e549acdfb5a8d9def2cd5c` | Mach-O editing, code-signature tests, entitlements, tweak injection, certificate/profile handling and nested bundle workflows. |
| AltLoad | `62a0a5f483a3405fbedbd679057c44ecc85ec859` | Rust signing/Mach-O core, entitlement preparation, certificate selection and app-side signing integration. |
| iLoaderX | `37b6bf720ff2facd875ed1e162f078c781339dc9` | Mach-O editor, signing teams, certificate/profile UI, tweak injector and code-signature regression tests. |
| Feather | `dcd33d8483120d6c59cf20add4993e9920c39226` | Signing workflow, certificate inspection, dylib/framework selection and user-configurable signing options. |
| RyukSign | `ab42e0b7d726de95a8e51cd0926a1fc25a399aa9` | Signing orchestration, batch signing, presets, tweak lifecycle, signing logs and certificate status. |
| Ksign | `c14dedc0c9dadb669021cce83435b14f781b8412` | Signing handler, certificate storage, Mach-O utilities, tweak/framework management and package output. |
| KorSign | `f20892f43177476ef769b2ac76fc038f87d963ec` | Signing and archive-preparation gates, install-state integration, certificate storage and signing diagnostics. |
| Odysseus | `6ec6d6062ed6ccc3460fdb6b16323c03dbcc4cbd` | Signing/authentication boundaries and the implications of its separately licensed components. |
| SignOs | `a424b3542590ebab0ec46f6bfaf458556f2b11cb` | Signing handler, Mach-O utilities, certificate reader, tweak/framework options and signing configuration. |
| Quill | `7bb3257c0c241fe45172be82fcc3d92c46e10cc8` | Signing handler, Mach-O utilities, extension signing, tweak handling, entitlements reporting and signing history. |
| NexStore | `d4c7fc15cf187de1f0704ed6d23b36236e614a16` | Signing handler, certificate status, Mach-O utilities, tweak/framework options and profile/certificate UX. |
| DefianceSign | `f56aae30baab1cf32e8d78e29446af5212aa9668` | Signing and certificate storage, Mach-O utilities, archive preparation and shared signing workflow behavior. |
| SayoSign | `69fb936b56992dc6d287c0fce56408de76374344` | Low-level CMS, Mach-O and signing core; Apple account/certificate interaction and signing tests. |

## Cross-source engineering conclusions

1. **One explicit request contract.** Signing inputs, selected identity, profile assignments, device scope, entitlement overrides, package edits, injections and progress reporting must travel together. KagiStore's `SigningRequest` is the shared contract.
2. **Capability negotiation before mutation.** A backend must declare what it can perform. Unsupported work must be rejected before the archive is modified; backend names alone are not capability evidence.
3. **Nested code is not optional.** Framework binaries, extension executables, helper Mach-O files and loose images need deterministic discovery and deepest-first signing. Extension and companion app bundles need their own authorization profile.
4. **Profile authorization is cryptographic.** Team, App ID, certificate membership, device scope, entitlements, CMS trust and validity must agree. A plist that merely parses is not a signing authorization.
5. **The signature is a structured object.** Mach-O load commands, FAT slices, CodeDirectory page hashes, special slots, DER/XML entitlements, requirements, CMS signer binding and resource seals must be checked independently.
6. **Resource sealing is a package-wide invariant.** `_CodeSignature/CodeResources` must represent the staged resource set exactly, with safe path and symlink handling and bounded resource reads.
7. **A failed write is not a fallback opportunity.** A second signer must never run against a package that may already have been mutated by the first signer. Fallback is safe only after a typed pre-execution rejection.
8. **Diagnostics must preserve provenance.** Record requested backend, actual backend, failed stage, capability rejection and verification result without leaking private keys, passwords, raw account identifiers or UDIDs.

## KagiStore implementation map

| Phase 3 area | KagiStore implementation | State |
| --- | --- | --- |
| Unified request/configuration | `SigningRequest`, `SigningConfiguration`, `SigningCapabilities` | Implemented; platform validation pending |
| Native / Standard / Core | `NativeSigner`, `StandardSigner`, `CoreSigner` | Implemented; real Apple signing acceptance not device-verified |
| Auto routing | `AutoSigningPlan`, `AutoSigner`, `SignerSelector` | Implemented; fallback boundary hardened in this change |
| Preflight authorization | `SigningEligibility`, `ProfileValidator`, `CertificateProvider`, `EntitlementsPolicy` | Implemented; live Apple/OCSP behavior not device-verified |
| Nested bundle planning | `EmbeddedBinaryPlan`, `BundleSigningSupport`, per-target profile assignments | Implemented; device acceptance pending |
| Mach-O / CodeDirectory | `MachOImage`, `MachOFatImage`, `CodeSignatureBuilder`, `SignatureVerifier` | Implemented; Xcode tests not run |
| Resource seal | `CodeResourcesBuilder`, `CodeResourcesVerifier` | Implemented; archive fixture coverage exists, tests not run |
| Output integrity | staged output commit, structural verification, deep signature verification | Implemented; production IPA acceptance pending |
| Signing reports/history | `SigningReport`, `SigningHistoryRecord`, progress and failure diagnostics | Implemented; UX/device validation pending |
| Recovery | certificate health/self-healing and actionable failure guidance | Implemented; requires fresh verified revocation evidence |

## Changes made in this Phase 3 pass

- Auto signing now falls back only when a candidate returns a typed `SigningRunFailure` with no executed backend. An unclassified error is treated as terminal because the package mutation state is unknown.
- The generic signing-pipeline router now follows the same rule. Its explicit fallback option no longer retries another signer after an arbitrary runtime, signing, authorization or verification failure.
- Added regression tests for both sides of that boundary: unclassified failure stops the chain; explicit pre-execution rejection may continue to the next capable backend.
- Corrected the PKCS#12 diagnostic key-type branch so EC private keys are recognized as EC rather than being compared against the RSA key type twice.

## Explicit non-claims

- No third-party source code was copied or adapted.
- These source snapshots are evidence for behavior and design comparison, not proof that every file in every repository was exhaustively reviewed.
- The Swift/XCTest suite, Xcode build, physical-device signing/install and Apple-side acceptance have not been run in this remote-only pass. Tests are authored, not reported as passing.
- A generated signature that passes KagiStore's own verifier is not a guarantee that iOS will accept or launch the IPA. That final claim requires real-device validation.

## Signing workspace UI follow-up — engine selection surface

- Replaced the dense inline backend picker with a two-column card grid for Auto, Core, Native and Standard. Each card explains its purpose, visibly marks the current selection, and exposes a stable accessibility identifier and selected trait.
- Auto is labelled as the recommended default. The explanatory copy distinguishes Auto (the request coordinator) from Core (a composite route) and from the concrete Native and Standard signer implementations; it does not describe Auto as a fourth cryptographic engine.
- Preserved the existing persisted signing selection, so card selection continues to drive the same signing policy used by the signing/install pipeline. No parallel UI-only preference was introduced.
- Added UI-test assertions for the four choices and the default Auto selection.

### Engine architecture assessment — superseded by the Core execution implementation below

The earlier assessment that Core delegated its primary execution to Native is no longer current. Core now owns a separate staged executor and an immutable request plan. Auto remains a planner/router; Native and Standard remain separate concrete signer implementations. Core and the other engines share KagiStore-owned low-level archive, profile, Mach-O, CMS and verification primitives, but Core owns its orchestration and preflight policy. This is independent execution orchestration, not a claim that Core uses a different cryptographic algorithm.

The current route contract is:
- **Auto** selects Native for a simple main-app request, Core when nested targets or injection work require the advanced path, and records the concrete executor.
- **Core** performs deterministic preflight and its own staged execution. Standard fallback is opt-in and can occur only after a pre-execution capability rejection.
- **Native** uses the platform signing facilities.
- **Standard** uses the parser-and-CMS signing path.
- No engine may be retried after execution begins; authorization, signing, cancellation and verification failures are terminal.

## Core advanced planning and Signing Workspace implementation

- Added `CoreSigningPlan`, an immutable request-specific pre-execution plan. It validates local regular-file input, rejects symlink input, prevents output-overwriting-input, verifies the output directory is writable, inspects the IPA bundle identifier, checks identity/profile validity and main-bundle team/App ID coverage, and validates injection payload file boundaries.
- The plan records a deterministic stage list and the request's required capability set. Core emits plan diagnostics before invoking any signing backend; a failed preflight therefore happens before signing execution. Core uniquely declares `.deterministicPlanning` and `.artifactBoundaryValidation`; those capabilities remain available even when Standard fallback is disabled, and routing diagnostics name them explicitly.
- Added a separate `CoreSigningExecutor` and routed Core through it rather than calling `NativeSigner.sign` or `StandardSigner.sign` for the primary execution path. Core now owns its staged orchestration over KagiStore's shared archive, package-edit, injection, profile, Mach-O, CMS, structural-verification and deep-verification primitives. Standard remains an optional pre-execution capability fallback only; runtime/authorization/signing/verification failures are terminal.
- Added engine selection cards and explicit pre-execution fallback policy to the package Signing Workspace, alongside the existing identity, per-bundle profile, entitlement, package-edit/injection, batch, history and delivery controls.
- Added a compact Quick Signing sheet from package preparation. Auto is its default engine; it chooses a usable pinned/preferred identity, resolves a compatible profile for every planned bundle, selects an available delivery channel, rechecks the retained package digest immediately before queueing, and submits through the same strict signing queue. If an identity/profile cannot be resolved safely, Quick Sign stays disabled and the user can open Full Signing Workspace.
- Added source-level regression guards in `scripts/tests/test_signing_workspace.py` for Core preflight ordering, package/output safety, stage reporting, workspace engine choices and Quick-to-Full review routing.

### Remaining Core engine work

- **Implemented in this continuation:** Core preflight now hashes the input IPA and rechecks its SHA-256 before staging and after extraction; it keeps original and edited main bundle identifiers distinct; it validates a complete one-to-one assignment map for the exact edited signing targets; and it surfaces workspace-cleanup failures with the recoverable workspace path.
- **Implemented and verified at source level:** nested code is scheduled deepest-first; each bundle's loose images are signed before its resource seal, and its executable is signed after that seal. The shared KagiStore signing primitive owns this ordering; Core does not fork a second nested-code signer.
- **Implemented:** `CoreSigningExecutionJournal` tracks each planned stage through running/completed/failed/cancelled states, records the temporary workspace and output-destination lifecycle, records staged-output recovery artifacts when cleanup fails, and emits a concise journal summary to signing logs. It stores paths and states only, not credential or package contents.
- **Implemented in Auto routing:** a main-only profile assignment no longer falsely classifies the request as nested work and force-routes it to Core. Regression coverage covers main-only, nested and legacy nested-profile request shapes.
- **Implemented in Quick and Full Signing Workspace:** queue selections are snapshotted before asynchronous digest verification; controls are locked during queueing; the Full Workspace prevents duplicate queue actions; Auto remains the persisted default and historical automatic values migrate to Auto.
- **Still required before production completion:** execution of the Python source-contract suite; Swift 6/Xcode compilation and XCTest; representative real-IPA signing/verification fixtures; and physical-device validation. Those platform validations were not available in this environment, so this document does not claim them as passed. The execution journal is currently in-memory and emitted to the signing log; durable journal persistence is not claimed.

## Unit 3 continuation — nested profile resolution hardening

The final source-to-code pass found a mismatch between Core's immutable preflight plan and the shared profile-matching contract: SigningEligibility and BundleSigningSupport support resolving a unique nested-bundle profile from the eligible imported profile set, but CoreSigningPlan previously created only the main-bundle assignment when the caller supplied no explicit assignment map. Its exact-target coverage check then rejected otherwise resolvable nested app/extension requests.

The Core plan now resolves nested assignments before any archive mutation:

- Candidate profiles must be valid, cover the exact nested bundle identifier, match the active signing team, contain the selected signing certificate, and be eligible for the selected device scope.
- With no explicit assignment map, Core uses the shared exact-App-ID-before-wildcard preference and selects only when exactly one preferred eligible profile remains.
- If automatic selection is ambiguous or no eligible candidate exists, preflight refuses with a target-specific reason; it never chooses the earliest-expiring or otherwise arbitrary profile.
- When the user supplies explicit assignments, every signing target must be assigned. An explicit profile is accepted only if it is independently eligible for that target. An explicitly selected valid wildcard remains available even when another exact profile exists, preserving the existing user-choice contract.
- The main bundle remains bound to its selected main profile; nested targets cannot reuse that profile.

Added regression cases for unique automatic selection, ambiguous automatic selection, valid explicit selection, ineligible explicit selection, and incomplete explicit maps. The existing exact-target coverage tests remain in place.

### Source provenance

This is a KagiStore-owned correction informed by the previously reviewed nested-profile matching and signing-workflow behavior in BariStore, SideInstaller, iLoaderX, Feather, RyukSign, Ksign, Quill and SayoSign. It uses KagiStore's existing ProfileMatcher, SigningEligibility, and BundleSigningSupport contracts. No third-party source code, UI, or dependency was copied or adapted; the excluded user-owned repositories were not used.

### Validation boundary

Remote source changes and GitHub branch/PR metadata are checked. The new Swift regression tests are authored but not executed. As previously requested, the full test/build/CI validation pass remains deferred until the roadmap's final validation stage. No Xcode build, XCTest run, Apple-side signing acceptance, or physical-device validation is claimed.
