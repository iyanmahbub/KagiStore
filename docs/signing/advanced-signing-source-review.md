# Advanced signing source review

**Reviewed snapshots**

| Project | Revision | Root license | Relevant source paths reviewed |
| --- | --- | --- | --- |
| Feather | `dcd33d8483120d6c59cf20add4993e9920c39226` | GPL-3.0 | `Feather/Backend/Observable/OptionsManager.swift`; `Feather/Views/Settings/Signing Options/ConfigurationView.swift`; `Feather/Utilities/Handlers/SigningHandler.swift`; `Feather/Utilities/Handlers/ZsignHandler.swift`; signing and certificate views/handlers |
| KorSign | `f20892f43177476ef769b2ac76fc038f87d963ec` | GPL-3.0 | `KorSign/Backend/Observable/OptionsManager.swift`; `KorSign/Backend/Observable/EntitlementsManager.swift`; `KorSign/Utilities/InfoPlistPlan.swift`; `KorSign/Views/Signing/Entitlements/SigningEntitlementsEditorView.swift`; `KorSign/Views/Signing/InfoPlist/SigningInfoPlistView.swift`; `KorSign/Views/Signing/Shared/SigningAdvancedView.swift` |
| Odysseus | `6ec6d6062ed6ccc3460fdb6b16323c03dbcc4cbd` | GPL-3.0 | `Feather/Backend/Odysseus/ODSignPipeline.swift`; `Feather/Backend/Certificates/ODOCSPChecker.swift`; `Feather/Backend/Certificates/ODCertificateStatusStore.swift`; `SideSign/Sources/CodeSigning/CodeSignerAPI.swift`; `SideSign/Package.swift` |

Repository root `LICENSE` files declare GNU GPL version 3. Odysseus's vendored SideSign package has its own `SideSign/LICENSE` declaring AGPL-3.0. The inspected app projects use Swift Package Manager dependencies (including Zsign, archive libraries, and UI/network packages); SideSign's manifest declares swift-crypto `4.3.1` plus CodeSignKit, GSACryptoKit, libdeflate, and AnisetteKit branch dependencies. Feather's Xcode project has an app target but no test target in the reviewed project file; KorSign's `tests/` contains Python production-source fixtures, including `test_library_persistence.py` and `test_signing_failure.py`, but no standalone entitlement-policy test; SideSign's package manifest defines only a library target, not a test target. No upstream source was copied and no dependency was added to KagiStore; the implementation below is an independent extension of KagiStore's existing request contract.

## Findings and fit

### Feather

`OptionsManager` JSON-encodes its broad signing options into `UserDefaults`. `ConfigurationView` exposes persistent exact-value replacement dictionaries for display names and bundle identifiers. `SigningHandler.modify()` stages an app copy, edits metadata and files, can inject/remove payloads, then delegates signing to `ZsignHandler`; `ZsignHandler` passes the selected certificate, profile, and optional entitlement-file path to Zsign. The app's `Options` model and UI expose many compatibility tweaks in addition to signing controls.

The metadata replacement dictionaries are useful automation, but KagiStore already has validated per-run metadata edits and an install-wide Package Options UI. Porting Feather's wide-ranging tweak set would duplicate unsafe or app-specific transformations without establishing equivalent policy. It was not selected for this change.

### KorSign

`Options` is a Codable, persistent signing preference model. `EntitlementsManager` keeps named plist files and a JSON manifest, and its editor supports nested plist values, raw editing, importing, searching, and comparison with certificate/profile values (`PlistDiff`). The Info.plist screen exposes searchable values, add/edit/delete/reset operations, common-key templates, raw editing, and an effective-value/status view. `InfoPlistPlan` expresses managed edits/removals and then applies user overrides.

KagiStore already has bounded, validated Info.plist edits and a package customization workflow, and its profile trust/reconciliation pipeline is separate from plist parsing. The specific actionable gap found was that `InstallRequest` already carried `EntitlementOverrides` and the signer already enforced `EntitlementsPolicy`, but there was no connected app UI to author/import requested entitlement dictionaries. That gap is addressed here with a bounded, independent authoring/import flow; it does not replace KorSign's full reusable entitlement library or Info.plist editor.

### Odysseus

`ODSignPipeline` combines certificate/Apple-ID identity selection, signing defaults, revocation gating, and download-sign-install actions. `ODCertificateStatusStore` persists check results, schedules refreshes, and reports status changes. The OCSP implementation records whether the response signature verified. SideSign's `CodeSignerAPI` prepares profiles and entitlements for the main app and extensions before calling its signer.

SideSign is not a suitable drop-in for KagiStore: it is separately AGPL-3.0, brings a large external dependency graph, and its reviewed `profile(for:)` falls back to the first supplied profile when an exact bundle-ID match is unavailable. KagiStore requires exact extension/profile authorization and fail-closed matching, so that fallback is specifically unsuitable. KagiStore already has its own CMS/profile trust boundary, exact extension matching, certificate validation/OCSP, cancellation/progress, and post-sign verification; no replacement engine was imported.

## Implemented adaptation: requested-entitlement authoring

Changed KagiStore paths:

- `KagiStoreKit/Sources/Signing/Contracts/EntitlementOverrides.swift` adds bounded XML/binary plist-dictionary import (512 KiB maximum) into the existing immutable snapshot contract. It reports malformed plist, non-dictionary root, and oversize input distinctly. Parsing is explicitly not trust or authorization.
- `KagiStore/App/State/PackageOptionsStore.swift` stores validated entitlement requests with the existing package options and supplies them to install requests.
- `KagiStore/Features/Store/PackageOptionsSheet.swift` exposes add/replace string values, removal, and bounded plist import in the existing shared package-customization UI, with a persistent reminder that requests are not profile grants. The advanced Signing Mode batch flow now links to these package options and submits them for each item.
- All relevant `InstallRequest` creation paths, the Signing Studio request builder, and `DownloadStore.startBatchSigning` now transport these values. The current `EntitlementsPolicy` continues to reconcile them against authenticated profile entitlements, and existing warnings report ungranted keys. Profile matching, extension authorization, CMS trust, and signature verification are unchanged.
- `KagiStoreKit/Tests/Signing/SigningTests.swift` adds regression coverage for successful import, non-dictionary rejection, and the size limit.

No entitlement or profile is treated as authorized based only on decoding a plist. The UI stores request material only; each queued run still reaches the existing signing-policy and profile checks.

## Validation and limits

Source inspection only establishes how the pinned snapshots are written; it does not prove Apple-platform signing behavior. KagiStore's Swift/Xcode toolchain is not available in this workspace, so XCTest and an iOS build cannot be run here. Run `scripts/test.sh` and an iOS simulator build in a supported Swift 6/Xcode environment before release. No CI, Release, Pages, or Unsigned IPA workflow was run.
