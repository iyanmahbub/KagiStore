# Source register

Every repository studied, at an exact commit, with the licence found in its own tree.
Entries are only listed with a commit when that commit was actually inspected.

## Pinned and inspected

| Repository | Commit | Licence in tree | Role |
| --- | --- | --- | --- |
| BariStore | `2fd0900a4e363a0556179a7af061876d6e8e6f2f` | MIT, © 2026 contributors | One file reused (OPACK); store/source architecture studied |
| SideInstaller | `1ee5ae6ee0964a79d7427559a81465ff8bdf9a2f` | "SideInstaller License", © 2026 FrizzleM — custom, non-commercial reading | Studied only: pairing control channel, host-side pairing |
| AltLoad | `1282eb48d5342766f497f9b61b69d51ae79f2507` | AltLoad v6.0, © mirazbakis — custom, non-commercial reading | Studied only: install/tunnel structure |
| iLoaderX | `51e0aa8337bc26f3119b8a021b49a824a249a6f4` | Ships SideInstaller's text (derivative) | Studied only: direct/tunnel flows, control-channel frames |

## Named but not yet inspected to a commit

The current brief names 26 repositories. Four were already pinned (above). The remaining
22 — RyukSign, Ksign, Feather, KorSign, Odysseus, SignOs, Quill, NexStore, DefianceSign,
SayoSign, AltStore, SideStore, LiveContainer, MultiStore, DLiPA, wax-signer, SideKick,
Apparition, ForgeSign-iOS, SwiftIPA, Feather-Installer, Purple-Installer — are **not**
recorded here with commits, because a canonical URL was not resolved and verified in this
environment. Recording a guessed identity would be worse than recording the gap: a wrong
pin silently attributes someone else's code.

Earlier fragments in this repository referred to 14 selected repositories and a 27-source
matrix. Those inventories were not reproducible from this tree (their local snapshots were
outside it) and have been removed; nothing in product code depends on them.

## What clearing this gap requires

For each of the 22: resolve the canonical URL, read the default branch's licence file,
pin a commit, then record the same four fields as the table above. Automated resolution
(`gh api search/repositories`) is available in this environment and is the next step; it
was not completed in this pass, and no feature decisions were made from unverified
repositories.

## Excluded by instruction

SofuTest, IyanZign, VexSign, KlyxSign — not consulted, not used as evidence.
