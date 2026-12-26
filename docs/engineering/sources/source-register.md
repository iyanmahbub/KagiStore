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

## Resolved and pinned in this pass

Canonical identity resolved through GitHub's API and pinned at the default branch head on
2026-12-26. Only repositories whose name and description made the identity unambiguous are
listed; anything ambiguous is below instead of guessed. `none` means the API reports no
licence file — that is not permission to reuse.

| Repository | Commit | Licence | Shape |
| --- | --- | --- | --- |
| RyukSign (`faroukbmiled/RyukSign`) | `e08e5c1bfa2a667cecb9a21411d88ee684b9ee18` | GPL-3.0 | On-device signer/store descended from the Feather lineage |
| Ksign (`Nyasami/Ksign`) | `c14dedc0c9dadb669021cce83435b14f781b8412` | GPL-3.0 | On-device signing app |
| Feather (`claration/feather`) | `dcd33d8483120d6c59cf20add4993e9920c39226` | GPL-3.0 | On-device installer/manager; the ancestor of several others |
| SignOs (`ihateios/SignOs`) | `a424b3542590ebab0ec46f6bfaf458556f2b11cb` | GPL-3.0 | On-device signing store with background signing |
| NexStore (`NexSideloading/NexStore`) | `d4c7fc15cf187de1f0704ed6d23b36236e614a16` | GPL-3.0 | Sideloading store |
| DefianceSign (`Ventspew/DefianceSign`) | `f56aae30baab1cf32e8d78e29446af5212aa9668` | GPL-3.0 | On-device IPA signer |
| SayoSign (`Asuka4scape-team/SayoSign`) | `69fb936b56992dc6d287c0fce56408de76374344` | GPL-3.0 | On-device signer with tweak injection |
| AltStore (`altstoreio/AltStore`) | `56854e66fef2eac32dad88dcbad1dc131d430e60` | AGPL-3.0 | Desktop companion: signing, refresh, AltServer |
| SideStore (`SideStore/SideStore`) | `0a83c781678775e7fb3732d9ce47ee7621890b2a` | AGPL-3.0 | On-device store with VPN-based pairing |
| LiveContainer (`LiveContainer/LiveContainer`) | `8db91242de6e8aba139bbb97dcd897dc7ea6294b` | AGPL-3.0 | Runs apps inside a container without installing them |
| DLiPA (`AhmedBafkir/DLiPA`) | `8bc61ee9d4642f2706b99e9012425c58077015b7` | none | App Store download client (ipatool-style) |
| wax-signer (`dylldev/wax-signer`) | `f5b745a15500cc48deda487ae6ad53e285d9fe6d` | Apache-2.0 | IPA signer/installer |
| Apparition (`illixion/Apparition`) | `85cd669d8b8563bcb2ada927f6950f4737df1460` | MIT | On-device signing for visionOS/iOS |
| ForgeSign-iOS (`Mesutcydev/ForgeSign-iOS`) | `a2d3913d4a22e85051956dbbe1904436a42d3478` | none | On-device IPA re-signer |
| SwiftIPA (`xsxs18-dev/SwiftIPA`) | `7b2ccbdd42fd23da1ae20f4316a300fecc505d89` | MIT | On-device IPA signer |
| Feather-Installer (`yodaluca23/Feather-Installer`) | `31a2a8dd2748cb2773f39b65bb4690fab9945903` | MIT | Certificate/installer helper for Feather |
| Purple-Installer (`username252510/Purple-Installer`) | `572ab3a0abb6d99b380ae8cdd29630693d51e76a` | MIT | Web tool that signs and installs for other clients |

Pinning is not study. No source file from any of these has been read yet, and no feature
decision rests on them; the table exists so the next pass starts from a fixed commit instead
of from a search result.

## Named, identity not resolved

These five were searched and **deliberately left unpinned**, because more than one plausible
repository carries the name and neither the name nor the description settles it: `KorSign`
(no name match at all), `Odysseus` (top matches are unrelated self-hosted tools), `Quill`
(editor and transcription projects, no iOS installer), `MultiStore` (an unrelated Android
store aggregator), `SideKick` (several unrelated developer tools). Recording a guess here
would silently attribute someone else's code to the brief.

Clearing them needs an exact URL or owner from the user, or a distinguishing detail
(screenshot, bundle identifier, author handle).

## Excluded by instruction

SofuTest, IyanZign, VexSign, KlyxSign — not consulted, not used as evidence.
