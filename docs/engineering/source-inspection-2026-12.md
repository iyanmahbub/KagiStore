# Source inspection — 2026-12-26 (30 repositories)

Scope: the four owner-maintained repositories and the 26 external references
named in the milestone, inspected against KagiStore at `879cd74`. Every commit
below was resolved through the GitHub API in this session; sizes and file counts
come from each repository's recursive tree at that commit, not from
documentation.

**Inspection depth is stated per repository.** "Tree and license" means
structure, licences, vendored components and file composition were reviewed, and
the source was **not** read line by line; no source-level feature claim is made
for those rows. Only "source read" rows were read in full.

No Apple hardware, Xcode, simulator or Swift toolchain was available. Executed
checks are recorded separately below; everything else is static inspection of
source text.

## Pinned repositories

### Owner-maintained

| Repository | Commit inspected | License | Blobs / Swift / C-family / test files / CI workflows | Inspection depth |
|---|---|---|---|---|
| `iyanmahbub/SofuTest` | `919b4bebda7a185a60502cba5ce7eb8866465a71` | GPL-3.0 | 1030 / 529 / 30 / 62 / 13 | Tree, licenses and vendored-component map: `NimbleKit/Sources/CNativeSigning/*` is SayoSign's C core (LICENSE + NOTICE present); repository also vendors RyukSign and SideSign |
| `iyanmahbub/IyanZign` | `cc9f39a4e054ce0badda70b151ad290947a979a0` | GPL-3.0 — repository header names Iyan Mahbub over the standard GPLv3-or-later text; GitHub's NOASSERTION is the added header, not a restriction | 293 / 184 / 1 / 11 / 14 | Tree and license text: `IyanZignCore/CodeSign/IZAppSigner.swift`, `IZCMSSigner.swift`, `SigningQueueService`, `CertificateHealth*` identified, not read |
| `iyanmahbub/VexSign` | `51902832e32adf22041ee6051d7043c7de65cc5b` | GPL-3.0 | 2002 / 1501 / 37 / 333 / 10 | **Source read**: `Docs/Audit/complete-implementation-verification-2026-11.md` (F-001/F-050/F-051/F-105), `Makefile`, `Tools/Release/verify_ci_gate.py`, `VexSign/Services/Injection/Planning/InjectionTargetAuthorization.swift`; 18 portable validation scripts executed |
| `iyanmahbub/KlyxSign` | `76d419c97a0edce7e101b5012608d9a20947ba5c` | AGPL-3.0 — reference only, not copied into this GPL-3.0 tree | 302 / 199 / 13 / 37 / 6 | Tree and license: `Core/VexMachO/VexMachO.c`, `Packages/VexShared/Sources/VexShared/SigningRules.swift`, `Tools/test-signing-core.py`; VexSign lineage confirmed |

### Group A — store, installation and pairing

| Repository | Commit inspected | License | Blobs / Swift / C-family / test files / CI workflows | Inspection depth |
|---|---|---|---|---|
| `barismd/BariStore` | `2fd0900a4e363a0556179a7af061876d6e8e6f2f` | MIT | 219 / 0 / 0 / 28 / 5 | tree and license only |
| `FrizzleM/SideInstaller` | `1ee5ae6ee0964a79d7427559a81465ff8bdf9a2f` | NOASSERTION — custom source-available, non-commercial; **no reuse** | 458 / 110 / 5 / 34 / 5 | tree and license only |
| `mirazbakis/AltLoad` | `1282eb48d5342766f497f9b61b69d51ae79f2507` | NOASSERTION — custom AltLoad License v6.0, non-commercial; **no reuse** | 322 / 119 / 1 / 1 / 4 | tree and license only |
| `iamgasgass/iLoaderX` | `51e0aa8337bc26f3119b8a021b49a824a249a6f4` | NOASSERTION — SideInstaller-family custom terms; **no reuse** | 626 / 122 / 5 / 34 / 3 | tree and license only |

### Group B — signing and sideloading

| Repository | Commit inspected | License | Blobs / Swift / C-family / test files / CI workflows | Inspection depth |
|---|---|---|---|---|
| `faroukbmiled/RyukSign` | `e08e5c1bfa2a667cecb9a21411d88ee684b9ee18` | GPL-3.0 | 527 / 400 / 6 / 1 / 2 | **Source read**: `RyukSign/Utilities/Handlers/SigningHandler.swift` (staging, edits, entitlement merge, keychain re-homing, ZsignC delegation) |
| `Nyasami/Ksign` | `c14dedc0c9dadb669021cce83435b14f781b8412` | GPL-3.0 | 251 / 189 / 2 / 0 / 1 | tree and license only |
| `claration/feather` | `dcd33d8483120d6c59cf20add4993e9920c39226` | GPL-3.0 | 224 / 149 / 3 / 0 / 3 | tree and license only |
| `korboybeats/KorSign` | `f20892f43177476ef769b2ac76fc038f87d963ec` | GPL-3.0 | 469 / 310 / 4 / 43 / 2 | tree and license only |
| `mirazbakis/Odysseus` | `6ec6d6062ed6ccc3460fdb6b16323c03dbcc4cbd` | GPL-3.0 | 316 / 232 / 3 / 0 / 1 | tree and license only |
| `ihateios/SignOs` | `a424b3542590ebab0ec46f6bfaf458556f2b11cb` | GPL-3.0 | 220 / 164 / 3 / 0 / 2 | tree and license only |
| `NuzProjects/Quill` | `15fce66063bf5c5bcb9e2d6dbc87b82f35d6cc13` | GPL-3.0 | 438 / 297 / 3 / 18 / 5 | tree and license only |
| `NexSideloading/NexStore` | `d4c7fc15cf187de1f0704ed6d23b36236e614a16` | GPL-3.0 | 220 / 151 / 3 / 0 / 2 | tree and license only |
| `Ventspew/DefianceSign` | `f56aae30baab1cf32e8d78e29446af5212aa9668` | GPL-3.0 | 303 / 197 / 2 / 0 / 1 | tree and license only |
| `Asuka4scape-team/SayoSign` | `69fb936b56992dc6d287c0fce56408de76374344` | GPL-3.0 | 146 / 31 / 25 / 7 / 1 | **Source read**: `core/src/sign.c` (`sign_bundle`, `bundle_ents`, `inject`, `sayo_sign_app`), `core/src/macho.c`, `core/src/cms.c` context |

### Group C — ecosystem and package references

| Repository | Commit inspected | License | Blobs / Swift / C-family / test files / CI workflows | Inspection depth |
|---|---|---|---|---|
| `altstoreio/AltStore` | `56854e66fef2eac32dad88dcbad1dc131d430e60` | AGPL-3.0 | 911 / 273 / 58 / 1 / 0 | **Source read**: `AltStoreCore/Model/Account.swift`; tree-level on provisioning/refresh paths |
| `SideStore/SideStore` | `0a83c781678775e7fb3732d9ce47ee7621890b2a` | AGPL-3.0 | 667 / 409 / 2 / 5 / 6 | tree and license only |
| `LiveContainer/LiveContainer` | `8db91242de6e8aba139bbb97dcd897dc7ea6294b` | AGPL-3.0 | 251 / 47 / 42 / 0 / 2 | tree and license only |
| `AhmedBafkir/DLiPA` | `8bc61ee9d4642f2706b99e9012425c58077015b7` | None declared | 7 / 0 / 0 / 0 / 0 | tree and license only |
| `dylldev/wax-signer` | `f5b745a15500cc48deda487ae6ad53e285d9fe6d` | Apache-2.0 | 435 / 211 / 0 / 117 / 2 | tree and license only |
| `huzaifah1530-bot/SideKick` | `50661c6ce2299f86023a24c5b7965b7fc54eee8a` | None declared | 379 / 142 / 0 / 53 / 1 | tree and license only |
| `lungustefan/MultiStore` | `209df7374ce50fe26a675b77d1454f16fb0b5138` | AGPL-3.0 | 561 / 309 / 2 / 7 / 7 | tree and license only |
| `illixion/Apparition` | `85cd669d8b8563bcb2ada927f6950f4737df1460` | MIT | 517 / 97 / 12 / 50 / 1 | **Source read**: `Probe/AppLimit.swift` in full (installd free-profile limit wording, NSSet parsing, team-prefix rule) |
| `Mesutcydev/ForgeSign-iOS` | `a2d3913d4a22e85051956dbbe1904436a42d3478` | None declared | 173 / 55 / 78 / 9 / 1 | tree and license only |
| `xsxs18-dev/SwiftIPA` | `7b2ccbdd42fd23da1ae20f4316a300fecc505d89` | MIT | 88 / 63 / 2 / 0 / 1 | tree and license only |
| `yodaluca23/Feather-Installer` | `31a2a8dd2748cb2773f39b65bb4690fab9945903` | MIT | 8 / 0 / 0 / 0 / 0 | tree and license only |
| `username252510/Purple-Installer` | `572ab3a0abb6d99b380ae8cdd29630693d51e76a` | MIT | 19 / 0 / 0 / 0 / 0 | tree and license only |
## Executed evidence

These checks ran in this environment (Linux, Python 3.11, gcc 12.2, no Swift
toolchain, no Apple SDK) on the pinned trees.

| Target | Command | Result |
|---|---|---|
| VexSign `5190283` | all 18 `Tools/Validation/security-validation/test_*.py` | **16 pass**, 2 fail (see below) |
| VexSign `5190283` | `Tools/Validation/security-validation/test_swift6_native_regressions.py` | 11 tests, pass |
| VexSign `5190283` | `Tools/Validation/security-validation/test_native_signing_core.py` | **blocked**: C core needs OpenSSL 3 development headers, absent here |
| VexSign `5190283` | `Tools/Validation/security-validation/test_native_promotion_evidence.py` | 49 tests, 2 fail |
| KagiStore | `make check` | **pass** (repository, website, feed, shell, diff checks + script tests) |
| KagiStore | `scripts/swift_syntax.py --strict` | **pass**, 518 Swift files parsed |

VexSign's two `test_native_promotion_evidence` failures are
`test_default_report_path_is_committable_in_this_repository`, which asserts
`git check-ignore` behaviour. It fails here only because the repository was
extracted from a tarball without `.git`, so the failure is environmental, not a
source defect. Recorded as such rather than as a finding against VexSign.

### What the executed evidence does and does not show

VexSign's own audit (`Docs/Audit/complete-implementation-verification-2026-11.md`,
§F-001, §F-051) states that `make verify` reports "90 gate(s) passed" while that
suite **skips its Swift step when `swiftc` is absent**. Their audit records a
shipped, invalid Swift construct (`for name where` without `in names` in
`InjectionTargetAuthorization.swift`) that those 90 gates did not catch, and
recommends "a parse-only check mandatory on every platform using a pinned parser"
plus an "invalid-source injection test". At the inspected commit `5190283` that
construct is fixed and the injection recommendation is still absent from the
scripts that ran here.

So: the passing portable gates prove static policy, structure and text-ratchet
consistency. They do not prove Swift compiles, that XCTest passes, that a
signature validates, or that an install succeeds. No repository in this set was
device-validated in this session, and none is claimed to be.

## Findings that changed a decision

**VexSign — the 90-gate suite does not cover Swift syntax (verified in source).**
`Docs/Audit/complete-implementation-verification-2026-11.md` §F-001 records
`make verify` → "90 gate(s) passed"; §F-051 records that the same run passed
while an invalid Swift construct was present, because the Swift step skips when
`swiftc` is missing. The audit calls this "Incorrect / High" and prescribes a
mandatory parse-only check plus an invalid-source injection test. This is direct
evidence that a green repository gate is not evidence about the code it does not
parse — and it is why KagiStore's gate is described as a syntax check, and why
its injection test was added in this session.

**VexSign — release gating exists and is real.** `Tools/Release/verify_ci_gate.py`
refuses a release unless GitHub check runs are green, treating skipped,
cancelled and missing checks as failure, and requires device evidence when
`--require-device` is set. That is stronger than KagiStore's release path and is
recorded as a deferred idea, not adopted here (KagiStore has no release-gate
script to extend yet).

**KlyxSign is the same lineage as VexSign.** `Config/VexSign.entitlements`,
`Platform/VexSignLiveActivity.swift`, `Packages/VexDesignSystem`,
`Packages/VexShared`, `Core/VexMachO` and
`.github/workflows/push-to-vexsign.yml` are shared. The two are **not**
independent references, and KlyxSign's AGPL-3.0 root makes it reference-only for
this GPL-3.0 tree.

**SofuTest vendors the references rather than reimplementing them.**
`NimbleKit/Sources/CNativeSigning/` is SayoSign's C core file-for-file
(`sign.c`, `macho.c`, `cms.c`, `p12.c`, `applecerts.c`, …) with `LICENSE` and
`NOTICE` retained, and the repository also contains RyukSign and SideSign
subtrees. Its signing quality is therefore inherited, not independently
demonstrated; it is a packaging reference, not a second implementation to
cross-check against.

**Three repositories have no implementation tree.** `AhmedBafkir/DLiPA` (7 blobs,
no source), `yodaluca23/Feather-Installer` (8 blobs, 0 Swift) and
`username252510/Purple-Installer` (19 blobs, no code) contain no signing or
installation implementation at the pinned commits. Nothing was adopted, and no
feature is attributed to them.

**Unlicensed repositories are excluded from reuse.**
`huzaifah1530-bot/SideKick`, `Mesutcydev/ForgeSign-iOS` and `AhmedBafkir/DLiPA`
declare no licence; `FrizzleM/SideInstaller`, `mirazbakis/AltLoad` and
`iamgasgass/iLoaderX` carry custom non-commercial terms. No code from these six
repositories was read for adoption or copied. `SideInstaller` and `iLoaderX`
share an almost identical vetting profile (228 vendored paths each) and belong to
one family, so they are not two independent sources.

## Comparison against KagiStore, and what was adopted

| Area | Strongest inspected source | KagiStore today | Decision |
|---|---|---|---|
| Apple Account / anisette provisioning | AltStore `AltSign` integration; VexSign `Packages/NativeSigning/Authentication/*` | existing account layer, unauthenticated paths fail closed | **Preserve.** No Apple-authorization behaviour was copied or weakened. |
| Pairing / device transport | SideStore, SideInstaller family (no reuse permitted), iDeviceKitten | existing device layer | **Preserve / defer.** No transport change. |
| PKCS#12 + profile parsing | KagiStore already owns it (`PKCS12Identity`, `ProvisioningProfile`) | implemented, CMS-gated | **Preserve.** |
| Entitlement authorization | SayoSign `bundle_ents`/app-group logic; RyukSign merge | KagiStore's `EntitlementsPolicy` is stricter: profile-grant-only, per-bundle | **Preserve KagiStore.** Both references widen grants; rejected. |
| Mach-O / CodeDirectory / CMS signing | SayoSign C core; KagiStore's native Swift path | implemented natively | **Preserve.** SayoSign's bundle order already matches. |
| IPA inspection | VexSign `NativeMachOInspection`; SwiftIPA | implemented (`IPAInspector`, integrity validator) | **Preserve.** |
| Install-failure diagnosis | **Apparition `Probe/AppLimit.swift`** — free-profile installed-app limit | **missing**: the message falls through to no guidance | **Adapted (implemented this session).** |
| Source / storefront feeds | AltStore, SideStore, Quill AltSourceKit | implemented | **Preserve.** |
| Release gating | VexSign `verify_ci_gate.py` | none | **Deferred**, recorded above. |

### Adopted: free-developer-profile app limit

Apparition documents a device refusal KagiStore could not explain: a fourth
install under a free Apple ID fails with
`maximum number of installed apps using a free developer profile` and names the
apps holding the three slots. KagiStore's `InstallFailureExplainer` returned no
guidance for it, so the user saw a signing-shaped error for a package that had
signed correctly.

Implemented in `KagiStoreKit/Sources/Installation/Diagnostics/FreeDeveloperProfileAppLimit.swift`:
recognise the refusal case-insensitively, recover the NSSet entries tolerantly
(quotes, backslashes, newlines, tabs), strip a leading team identifier only when
it is exactly ten upper-case ASCII letters or digits, deduplicate while
preserving device order, and distinguish "limit recognised, no apps named" from
"not this failure". `InstallFailureExplainer.guidance(for:)` routes it before the
keyword table so the downloads list shows which apps to remove.

Deliberately **not** adopted from Apparition: its removal and retry machinery,
its `installd` interaction and its UI. KagiStore only reports; it performs no
device action. Licence: MIT, compatible; the license text is copied to
`KagiStoreKit/Dependencies/LICENSE-Apparition` and the adaptation is recorded in
`NOTICE`.

## Repository state

`source-provenance-index.md` pins several repositories to older commits than the
ones inspected here — BariStore `5de7807`→`2fd0900`, SideInstaller
`a723386`→`1ee5ae6`, AltLoad `ddfc343`→`1282eb4`, iLoaderX `bc8f246`→`51e0aa8`,
RyukSign `f6f94b5`→`e08e5c1`, Quill `8c37786`→`15fce66`, KlyxSign
`729c6ae`→`76d419c`, Apparition (new row). Those pins are left untouched rather
than silently rewritten: the index describes what was inspected when it was
written, and this document records the current heads separately.
