# Licence matrix and reuse decisions

The decision column is what KagiStore actually did, not what it might do.

| Source | Licence (as found in tree) | Permits reuse? | Decision |
| --- | --- | --- | --- |
| BariStore | MIT © 2026 contributors | Yes, with notice | **Reused**: OPACK codec. Notice in `NOTICE`, full text in `KagiStoreKit/Dependencies/LICENSE-BariStore` |
| SideInstaller | Custom "SideInstaller License", © 2026 FrizzleM | No — custom terms, read as non-commercial; not legal advice | **Studied only.** No code, no translation, no renamed port |
| AltLoad | Custom, © mirazbakis | No — same reading | **Studied only** |
| iLoaderX | Derivative of SideInstaller's terms | No | **Studied only** |

## The other 22 named repositories

Seventeen are now pinned (`source-register.md`) and their licences fall into three classes,
each with a fixed consequence before any file is read:

| Licence class | Repositories | Consequence |
| --- | --- | --- |
| Copyleft — GPL-3.0 | RyukSign, Ksign, Feather, SignOs, NexStore, DefianceSign, SayoSign | Study only. KagiStore is GPL-3.0 itself, so reuse is *legally* possible, but these are sibling applications rather than libraries; nothing is reused without a notice and a recorded commit, and nothing has been |
| Copyleft — AGPL-3.0 | AltStore, SideStore, LiveContainer | Study only. AGPL's network clause is a real consideration for anything that could be merged here; no code has been taken |
| Permissive | wax-signer (Apache-2.0), Apparition, SwiftIPA, Feather-Installer, Purple-Installer (MIT) | Reusable in principle with notice and commit; none used yet |
| None stated | DLiPA, ForgeSign-iOS | No permission is granted by publishing source without a licence. Study only, no reuse |

Five names remain unidentified and are not listed as evidence anywhere.

## Rules applied

1. A licence is read from the pinned tree, not from a README or a marketplace listing.
2. Dependencies are checked separately from the repository's own licence; a permissive
   wrapper around a restrictive dependency does not make the dependency reusable.
3. Reuse requires preserving the notice and recording the exact commit and the files
   touched. `BariStore`'s OPACK is the only reused code, and it is recorded that way.
4. Studying is always permitted. Copying structure, renaming symbols, or translating
   function-by-function is not — those are the same act with extra steps, and this
   repository does not describe them as clean-room.
5. A restrictive licence is never a reason to drop a feature: the feature is implemented
   independently, from public protocol facts and from behaviour observed through study.

## Signing engines studied

Earlier reviews of signing sources (RyukSign, Ksign, and the zsign-family wrappers) are
folded into this decision: MIT/Apache licences on those projects are not a blocker, but
their complete signer was unsuitable unchanged — path-based PKCS#12 APIs without key
ownership cleanup, insufficient FAT-slice range validation in the reviewed parser path,
in-place mutation of the input, and a looser verification contract than KagiStore's
staged, non-exportable-key design. KagiStore keeps its own `Core`/`Native`/`Standard`
engines; nothing from those reviews was copied. The detailed review documents were removed
in the documentation consolidation; this paragraph is the preserved conclusion.

## Legal uncertainty, stated plainly

The "non-commercial" reading of the SideInstaller/AltLoad texts is an interpretation of
unusual licence language, recorded in the provenance note as a reading rather than advice.
KagiStore relies on no permission from either repository: nothing from them is in the
product, so the question does not arise for shipping code.
