# Phase 1 license and compatibility review

This is a conservative engineering screen, not legal advice. It reports GitHub license metadata and the repository-tree evidence available at the pinned commits; it is not a legal opinion about whether two works form one program, nor a full dependency/binary/provenance review. Full repository/commit/path records are in [source inventory](phase-1-source-inventory.md).

## KagiStore’s current provenance baseline

`KagiStoreCore/Legal/THIRD-PARTY-NOTICES.md` records:

- `KagiStoreCore/Sources/KagiCoreC/` and `KagiStoreCore/Sources/KagiNativeSignC/` as separately prefixed adaptations of the Core subsystem from GPL-3.0 SayoSign at `69fb936b56992dc6d287c0fce56408de76374344`; the full GPL text is included locally.
- `KagiStoreCore/Sources/Standard/Native/` as adapted from MIT Zsign (`2f6dc7aec937bb993c1c07384c25d391dc344c80`) with MIT text/copyright preserved.
- OpenSSL XCFramework package `3.3.3001` with Apache-2.0 license included; ElleKit has a pinned source commit and SHA verification.
- A claim that reference projects are consultation-only and no reference source files are included. This audit did not run similarity/copyright scanning, so it does not independently prove the negative claim. Review source history and vendored files when changing it.

`KagiStoreCore/Package.swift:28-30` uses a local OpenSSL package path; the manifest does not enumerate every vendored binary or transitive license. Keep `THIRD-PARTY-NOTICES.md`, `GPL-3.0.txt`, `StandardSigner-MIT.txt`, OpenSSL notices and ElleKit notices aligned with the actual archive contents.

## Compatibility screen across all 30 references

| License group | Repositories (abbreviated; exact SHA in source inventory) | Reuse posture |
|---|---|---|
| **GPL-3.0** | RyukSign, Ksign, Feather (`claration/feather`), KorSign, Odysseus, SignOs, Quill, NexStore, DefianceSign, SayoSign, SofuTest, VexSign | Root `LICENSE` text matches GPL-3.0; KagiStore already discloses specific GPL-derived components. A future adaptation could be compatible only subject to GPL-3.0 terms, source/notice obligations, accurate change marking and the actual combined-work analysis. Do not copy without recording exact origin and keeping the shipped corresponding-source/release process compliant. Repeated forks are not separate permissions or independent implementations. |
| **GPL-3.0-or-later (metadata `NOASSERTION`)** | IyanZign | The inspected root `LICENSE` explicitly grants GPL version 3 or any later version. Treat covered project source as GPL-3.0-or-later; assess vendored files separately. |
| **AGPL-3.0** | KlyxSign, AltStore, SideStore, LiveContainer, MultiStore | Root license text identifies GNU AGPL version 3. AGPL has network-interaction source offer conditions in addition to GPL-family duties. Do not reuse source absent explicit approval of project-wide license/distribution consequences and counsel review. For this audit, use as behavior/protocol reference only. |
| **MIT** | BariStore, Apparition, SwiftIPA, Feather-Installer, Purple-Installer | Root license text is MIT; preserve copyright/license notices and check nested components. A root MIT license does not automatically license third-party vendor directories. |
| **Apache-2.0** | wax-signer | Root text is Apache License 2.0 and a NOTICE file exists. Preserve LICENSE/NOTICE, review patent and attribution terms, and inspect per-package/vendored dependencies. |
| **Custom source-available, noncommercial** | SideInstaller and iLoaderX (`LICENSE.md`); identical license text at the inspected commits | Text permits personal/educational/non-commercial use and source-form distribution/incorporation with attribution and change marking, but prohibits commercial use and redistributing official IPA/builds without prior written authorization. Because KagiStore is a substantially similar sideloading/signing app and distributes packaged builds, treat copying as **not cleared** and request written permission; do not assume GPL/MIT compatibility. |
| **Custom source-available, restricted reuse** | AltLoad (`LICENSE.md`, Version 6.0 at inspected commit) | Text says it is not an open-source license; permits portions only in a non-commercial project that is not AltLoad as a whole or a substantially similar app, with credit. It restricts distributions/builds to official channels absent written permission. Since KagiStore is substantially similar, the stated reuse carve-out does not authorize copying into KagiStore; request explicit written permission. Section 9 separately identifies `apple-codesign-quick` as LGPL-2.1-or-later and StikPair as MIT Non-Commercial, alongside other independently licensed crates; inspect each component’s own notice. |
| **No root license located** | DLiPA (7 paths, no license file), SideKick (no root license path), ForgeSign-iOS (no root license; vendor OpenSSL text exists) | No permission to copy project source can be presumed. Request written permission or independently implement behavior. A dependency’s license does not grant a license to the repository’s own source. |

### License-file caveat for `NOASSERTION`

`NOASSERTION` is GitHub/API classification metadata, not the license text. At the pinned commits, the inspected root files show that SideInstaller and iLoaderX carry the same custom noncommercial/source-form license; AltLoad carries a distinct source-available, noncommercial license with an exclusion for substantially similar apps; and IyanZign explicitly grants GPL-3.0-or-later. These are summarized above. They require component-level review and are not interchangeable. The repository license does not necessarily cover vendored or generated files; inspect those separately before any future reuse.

### Related projects and fork effect

GitHub metadata confirms KorSign → RyukSign, Quill → Feather, SideStore → AltStore, and MultiStore → SideStore. Selected file trees also show common `AltSourceKit`, `NimbleKit`, Feather/RyukSign structures across Ksign, Feather, SignOs, NexStore, and others; exact shared authorship/derivation beyond the GitHub parent relationships is not asserted here. Odysseus and SofuTest both have a matching `SideSign/Sources/Anisette/RemoteAnisetteDataProvider.swift` implementation structure. Do not double-count these as independent evidence or treat a fork license as a clean-room implementation.

## Dependency and technical-license controls

1. **Track the component, not just the repository.** Maintain a per-file/source module inventory with origin SHA, path, SPDX/text license, modifications, and shipped target.
2. **Audit nested vendoring.** Look at `LICENSE`, `NOTICE`, package manifests, git submodules, binary frameworks, Rust/C dependencies, generated sources and static assets. Root repository metadata is insufficient.
3. **Separate architecture references from copied expression.** Protocol names, observed public API requirements and test scenarios can inform independent work; do not paste implementation text or port distinctive structure without rights review.
4. **Record transformations.** For GPL/AGPL-derived material, preserve the original notice, clearly mark local changes, include full terms and meet corresponding-source/distribution obligations applicable to the actual distribution. Consult counsel for app-store signing/installation conditions and the exact work boundary.
5. **Review the artifact, not only the repo.** Inspect the built IPA and extensions for GPL-derived object code, copied vendor sources, embedded licenses, framework notices, signatures and source-offer documentation.
6. **No enterprise certificates or credentials.** None are recommended or included; do not use certificates/configuration artifacts found in public repositories as a sourcing shortcut.

## Reuse disposition for this phase

- **No new code reuse is recommended.** Audit outputs are documentation only.
- Existing SayoSign and Zsign provenance appears explicitly documented in KagiStore. The next legal-quality step is to compare current vendored content against those pinned sources and verify release-source availability/notice inclusion, not to copy more upstream code.
- Potential MIT/Apache candidates (`SwiftIPA`, `Apparition`, `wax-signer`) are reference-only pending a file-level provenance and dependency review. Their licenses are not blanket permissions for their bundled dependencies.
- AGPL, no-license, and custom restrictive-license sources are not cleared for copy/adaptation in KagiStore; for SideInstaller, iLoaderX and AltLoad, obtain written authorization before contemplating reuse. IyanZign’s root text resolves the `NOASSERTION` metadata to GPL-3.0-or-later.
