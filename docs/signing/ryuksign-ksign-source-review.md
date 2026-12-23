# RyukSign and Ksign signing-source review

Reviewed against immutable source snapshots on 2026-12-18. This is a source comparison and attribution record, not a claim that either upstream project or KagiStore has been validated by Apple signing services.

## Revisions and licenses

| Repository | Revision inspected | License observed | Signing implementation dependency |
| --- | --- | --- | --- |
| [faroukbmiled/RyukSign](https://github.com/faroukbmiled/RyukSign/tree/f6f94b5b80af0bb6c1d8effcd0144235e2185296) | `f6f94b5b80af0bb6c1d8effcd0144235e2185296` | GPL-3.0, root `LICENSE` | `Zsign` submodule at `2f6dc7aec937bb993c1c07384c25d391dc344c80`; `https://github.com/faroukbmiled/zsign`; MIT, submodule `LICENSE` |
| [Nyasami/Ksign](https://github.com/Nyasami/Ksign/tree/c14dedc0c9dadb669021cce83435b14f781b8412) | `c14dedc0c9dadb669021cce83435b14f781b8412` | GPL-3.0, root `LICENSE` | `Zsign` submodule at `6ffe703df73ef9069adacdbb19d571f11a69a801`; `https://github.com/khcrysalis/Zsign-Package`; MIT, submodule `LICENSE`; the submodule also carries `LICENSE_LC` (Apache-2.0 attribution/license material) |

The application projects are GPL-3.0. This review does not copy or adapt their application code. The two Zsign snapshots are separate MIT-licensed submodules, but KagiStore does not incorporate them: its existing signing engines and verification pipeline are the implementation to improve, and adding another signer would duplicate that architecture. No legal compatibility conclusion is implied by this engineering choice.

## Source paths inspected and behavior observed

### RyukSign

- `RyukSign/Utilities/Handlers/SigningHandler.swift`: stages a copy, applies bundle edits and injection/removal operations, invokes `ZsignHandler`, then moves/registers the result. It captures the main app's original bundle ID before edits. The handler checks its asynchronous signing error after moving/registering, which is a recovery/commit-order risk if signing reports failure.
- `RyukSign/Utilities/Handlers/ZsignHandler.swift`: passes app, provisioning-profile, P12, password, and optional entitlement paths to Zsign; logs captured output; translates the completion result to a stored error. The immediate Zsign return value is discarded.
- `RyukSign/Utilities/CertificateReader/CertificateReader.swift` and `.../Models/CertificateModel.swift`: find an XML plist payload inside the profile bytes and decode fields such as expiry, team IDs, developer certificates, devices, and entitlements. This is extraction/parsing only; it does not authenticate the CMS envelope.
- `RyukSign/RyukSignTests/RyukSignTests.swift`: tests repository JSON decoding and repository-code deobfuscation. These are not signing, certificate, profile-authenticity, archive-integrity, or cancellation regressions.
- Zsign `src/bundle.cpp`: discovers `.app`, `.appex`, `.framework`, and `.xctest` bundles; generates CodeResources; descends into nested bundles before signing their containing bundle executable; and selects among signing assets for nested bundles using a suffix comparison against the bundle ID. This is not a safe substitute for independently verifying exact profile authorization for each bundle.
- Zsign `swift/zsign.swift` and `swift/zsign.mm`: bridge the Swift call into the C++ signer. Zsign's Swift package depends on `krzyzanowskim/OpenSSL` (declared from `3.3.3001`). The included `test/*/test.*` scripts require external fixture IPAs, P12s, and profiles; they are smoke scripts rather than self-contained unit tests.

### Ksign

- `Ksign/Ksign/Utilities/Handlers/SigningHandler.swift`: copies/modifies the app, invokes `ZsignHandler`, then moves/registers the output before checking the stored signing error. Its failure path has the same risk of publishing/registering a result before the completion error is examined.
- `Ksign/Ksign/Utilities/Handlers/ZsignHandler.swift`: invokes `Zsign.sign` with the chosen certificate/profile and records its completion error; the synchronous bridge return is discarded.
- `Ksign/Ksign/Utilities/CertificateReader/CertificateReader.swift` and `.../Models/CertificateModel.swift`: parse profile plist fields from the XML portion of the input, with no CMS authenticity verification in this reader.
- `Ksign/Ksign/Utilities/Handlers/TweakHandler.swift`: discovers and places extension bundles as tweak payloads. Its signing path still delegates to Zsign; this is not a profile-verification or extension authorization engine.
- The Ksign checkout contains a shared test scheme but no checked-in `KsignTests` source files at the inspected revision. Its declared Zsign Swift package also depends on `krzyzanowskim/OpenSSL` from `3.3.3001`; its package uses Objective-C++ sources.
- Ksign's `license_plist.yml` records separate licenses for Zsign, LiveContainer material, and ElleKit. Those bundled-license notices do not change the root Ksign license.

## Mapping to KagiStore's existing architecture

| Concern | KagiStore path(s) | Result of comparison |
| --- | --- | --- |
| Certificate identity import, private-key match, and validity | `KagiStoreKit/Sources/Certificates/Identity/PKCS12Identity.swift`; `KagiStore/Features/Certificates/ImportCertificateSheet+Persistence.swift` | Already modeled and validated; no parallel importer added. |
| Provisioning profile parse and CMS/trust verification | `KagiStoreKit/Sources/Provisioning/Profiles/ProvisioningProfile.swift`; `Profiles/CMS/ProfileCMSVerifier.swift`; `Profiles/DeveloperCertificateAuthorizer.swift` | Parsing is explicitly distinct from CMS authenticity; unverified profiles are ineligible. The upstream XML-only reader is not reused. |
| Expiry, team, certificate membership, and device eligibility | `KagiStoreKit/Sources/Signing/Preparation/SigningEligibility.swift`; `Provisioning/Profiles/ProvisioningProfile.swift`; `Certificates/Revocation/OCSPRevocation.swift` | Signing preflight checks profile and identity validity, identity-certificate membership, team agreement, device eligibility, and fresh verified OCSP status. |
| Exact/scoped-wildcard profile selection and extension independence | `KagiStoreKit/Sources/Provisioning/Matching/ProfileMatcher.swift`; `Signing/Preparation/SigningEligibility.swift`; `Signing/Preparation/BundleSigningSupport.swift` | Matching is based on the actual `CFBundleIdentifier` read from each extension's `Info.plist`. Exact App IDs outrank covering wildcards; ambiguity and uncovered extensions fail closed. The main profile is not implicitly substituted. |
| `.appex` filename and source/original extension-ID fallback | Current profile matching inputs carry the bundle ID, not a filename-derived or original-ID authorization alias. | Not implemented: a filename or stale identifier is not an authorization identity. Do not use these as fallbacks unless a future, explicit source-to-final-ID mapping can preserve and validate the final bundle/profile relationship. Current behavior rejects an uncovered final extension ID. |
| Entitlement resolution and final consistency | `KagiStoreKit/Sources/Signing/Preparation/EntitlementsPolicy.swift`; `Signing/Verification/StructuralVerifier.swift`; `Signing/Engines/Native/Verification/SignatureVerifier.swift` | Profile grants are reconciled with requested entitlements and final signed identity; no entitlements are fabricated from untrusted plist extraction. |
| Nested signing order, resource seals, and progress/cancellation | `KagiStoreKit/Sources/Signing/Preparation/BundleSigningSupport.swift`; shared signer engines and `SigningRequest` | Existing staged engine signs nested code before parent seals/executables and propagates cancellation/progress. Keep a single implementation. |
| Archive safety, output commit, and post-sign verification | `KagiStoreKit/Sources/IPA/`; `KagiStoreKit/Sources/Signing/Verification/StructuralVerifier.swift`; `KagiStoreKit/Sources/Signing/Engines/Native/Verification/SignatureVerifier.swift` | Existing archive constraints and structural/deep verification are stricter than adopting the upstream callback flow; preserve atomic output/recovery and verify before promotion. |

## Changes from this review

No upstream code was copied. Added provisioning regression coverage in `KagiStoreKit/Tests/Provisioning/ProfileMatcherTests.swift` for profiles whose creation date is in the future and for rejecting a profile whose App ID merely resembles an extension filename instead of covering its actual bundle identifier. Existing focused suites already cover exact-over-wildcard matching, extension-specific profiles, uncovered/ambiguous extensions, expired and unauthenticated profiles, certificate/team/device policy, nested bundles, archive failures, and cancellation.

The source-only upstream test suites do not establish Apple compatibility. KagiStore's existing verifiers establish specific structural and cryptographic properties but do not establish Apple-wide acceptance or runtime installability on a particular device.
