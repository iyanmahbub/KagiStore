# Source inspection — the 26-repository eligible pool

Scope: the 26 external repositories named by the current mission, inspected
against KagiStore. Every commit below was resolved through the GitHub API; sizes
and file counts come from each repository's recursive tree at that commit, not
from documentation.

The four owner-maintained projects (SofuTest, IyanZign, VexSign, KlyxSign) are
**excluded** from this source pool. They are not used as sources, test evidence,
or design inputs anywhere in this repository, and no row, finding, or executed
result for them is recorded below.

**Inspection depth is stated per repository.** "Tree and license" means
structure, licences, vendored components and file composition were reviewed and
the source was **not** read line by line; no source-level feature claim is made
for those rows. Only "source read" rows were read in full.

No Apple hardware, Xcode, simulator or Swift toolchain was available.


## Group A — store, installation and pairing

| Repository | Commit inspected | License | Blobs / Swift / C-family / test files / CI workflows | Inspection depth |
|---|---|---|---|---|
| `barismd/BariStore` | `2fd0900a4e363a0556179a7af061876d6e8e6f2f` | MIT | 219 / 0 / 0 / 28 / 5 | tree and license only |
| `FrizzleM/SideInstaller` | `1ee5ae6ee0964a79d7427559a81465ff8bdf9a2f` | NOASSERTION — custom source-available, non-commercial; **no reuse** | 458 / 110 / 5 / 34 / 5 | tree and license only |
| `mirazbakis/AltLoad` | `1282eb48d5342766f497f9b61b69d51ae79f2507` | NOASSERTION — custom AltLoad License v6.0, non-commercial; **no reuse** | 322 / 119 / 1 / 1 / 4 | tree and license only |
| `iamgasgass/iLoaderX` | `51e0aa8337bc26f3119b8a021b49a824a249a6f4` | NOASSERTION — SideInstaller-family custom terms; **no reuse** | 626 / 122 / 5 / 34 / 3 | tree and license only |

## Group B — signing and sideloading

| Repository | Commit inspected | License | Blobs / Swift / C-family / test files / CI workflows | Inspection depth |
|---|---|---|---|---|
| `faroukbmiled/RyukSign` | `e08e5c1bfa2a667cecb9a21411d88ee684b9ee18` | GPL-3.0 | 527 / 400 / 6 / 1 / 2 | **Source read**: `RyukSign/Utilities/Handlers/SigningHandler.swift` (staging, metadata edits, entitlement merge, keychain re-homing, ZsignC delegation) |
| `Nyasami/Ksign` | `c14dedc0c9dadb669021cce83435b14f781b8412` | GPL-3.0 | 251 / 189 / 2 / 0 / 1 | tree and license only |
| `claration/feather` | `dcd33d8483120d6c59cf20add4993e9920c39226` | GPL-3.0 | 224 / 149 / 3 / 0 / 3 | tree and license only |
| `korboybeats/KorSign` | `f20892f43177476ef769b2ac76fc038f87d963ec` | GPL-3.0 | 469 / 310 / 4 / 43 / 2 | tree and license only |
| `mirazbakis/Odysseus` | `6ec6d6062ed6ccc3460fdb6b16323c03dbcc4cbd` | GPL-3.0 | 316 / 232 / 3 / 0 / 1 | tree and license only |
| `ihateios/SignOs` | `a424b3542590ebab0ec46f6bfaf458556f2b11cb` | GPL-3.0 | 220 / 164 / 3 / 0 / 2 | tree and license only |
| `NuzProjects/Quill` | `15fce66063bf5c5bcb9e2d6dbc87b82f35d6cc13` | GPL-3.0 | 438 / 297 / 3 / 18 / 5 | tree and license only |
| `NexSideloading/NexStore` | `d4c7fc15cf187de1f0704ed6d23b36236e614a16` | GPL-3.0 | 220 / 151 / 3 / 0 / 2 | tree and license only |
| `Ventspew/DefianceSign` | `f56aae30baab1cf32e8d78e29446af5212aa9668` | GPL-3.0 | 303 / 197 / 2 / 0 / 1 | tree and license only |
| `Asuka4scape-team/SayoSign` | `69fb936b56992dc6d287c0fce56408de76374344` | GPL-3.0 | 146 / 31 / 25 / 7 / 1 | **Source read**: `core/src/sign.c` (`sign_bundle`, `bundle_ents`, `inject`, `sayo_sign_app`), `core/src/macho.c`, `core/src/cms.c` context |

## Group C — ecosystem and package references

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

## Findings that changed a decision

**Three repositories have no implementation tree.** `AhmedBafkir/DLiPA` (7 blobs,
no source), `yodaluca23/Feather-Installer` (8 blobs, 0 Swift) and
`username252510/Purple-Installer` (19 blobs, no code) contain no signing or
installation implementation at the pinned commits. Nothing was adopted and no
feature is attributed to them.

**Unlicensed repositories are excluded from reuse.** `huzaifah1530-bot/SideKick`,
`Mesutcydev/ForgeSign-iOS` and `AhmedBafkir/DLiPA` declare no licence;
`FrizzleM/SideInstaller`, `mirazbakis/AltLoad` and `iamgasgass/iLoaderX` carry
custom non-commercial terms. No code from these six was read for adoption.
`SideInstaller` and `iLoaderX` share an almost identical vetting profile (228
vendored paths each) and belong to one family, so they are not two independent
sources.

**AGPL-3.0 references are not copied.** `altstoreio/AltStore`,
`SideStore/SideStore`, `LiveContainer/LiveContainer` and
`lungustefan/MultiStore` are read for architecture only; this repository is
GPL-3.0 and no AGPL-3.0 source is reproduced in it.

**Entitlement widening was rejected.** `RyukSign`'s `SigningHandler` merges
grants from the app's existing binary and drops Apple-managed groups; SayoSign's
`bundle_ents` is similar. KagiStore keeps its profile-grant-only policy, which
fails closed instead. `covers()`'s prefix-aware wildcard rule is the one
wax-signer (Apache-2.0) adaptation already recorded in `NOTICE`.

## Adopted: free-developer-profile app limit

`illixion/Apparition` @ `85cd669d8b8563bcb2ada927f6950f4737df1460`, MIT,
`Probe/AppLimit.swift` documents a device refusal KagiStore could not explain: a
fourth app under a free Apple ID fails with "maximum number of installed apps
using a free developer profile" and names the three apps holding the slots.
`InstallFailureExplainer` returned no guidance for it, so the downloads list
showed a signing-shaped error for a package that had signed correctly.

`KagiStoreKit/Sources/Installation/Diagnostics/FreeDeveloperProfileAppLimit.swift`
recognises the refusal case-insensitively, recovers the NSSet entries tolerantly,
strips a leading team identifier only when it is exactly ten upper-case ASCII
letters or digits, and separates "limit recognised, no apps named" from "not this
failure". Only diagnosis is adapted; no removal, retry, or device action is
copied. Licence text: `KagiStoreKit/Dependencies/LICENSE-Apparition`.
