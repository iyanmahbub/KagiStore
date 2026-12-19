# Sources and attribution

KagiStore is GPL-3.0. This file records the reference repositories audited
for the architecture run, their licenses, and what was taken from each.
Adaptation policy:

- **GPL-3.0 upstreams** may contribute code; adapted code is re-voiced in
  KagiStore's own naming, comments, and structure, and ships under this
  repository's GPL-3.0 license.
- **MIT / Apache-2.0 upstreams** may contribute code under their terms.
- **Unlicensed upstreams** contribute ideas only — no code.
- **No third-party runtime, SDK, vendored signer, or package** is ever
  taken: signing, archives, and networking stay on Apple frameworks and
  first-party code.
- Static guards live in `scripts/check_repo.py` (forbidden tokens,
  third-party imports, AI-era naming, secret redaction, subsystem
  boundaries).

Repositories behind the legacy-token guard were audited during the
initial assembly of this repository and are intentionally not re-listed
here; the run report names them.

## Audited references

| Repository | License | Disposition | Where it landed |
|---|---|---|---|
| `murk-sus/SayoSign` | GPL-3.0 | Structure adapted: three-signer family, deep post-sign verification stages | `Signing/Backends/Native`, `Signing/Selection` |
| `faroukbmiled/RyukSign` | GPL-3.0 | Structure adapted: staged resign flow (stage → modify → sign → verify). Its vendored zsign signer was **not** taken | `Signing/Backends/Standard` |
| `iyanmahbub/IyanZign` | GPL-3.0 | Same-author baseline: code-directory layout facts, signer report shape, OCSP handling | `Signing/Backends/Native` verification, `Certificates/Revocation` |
| `iyanmahbub/VexSign` | GPL-3.0 | Same-author baseline: signer service and selection structure. Its vendored C++ signer was **not** taken | `Signing/Selection` |
| `iyanmahbub/KlyxSign` | AGPL-3.0 | Same-author baseline: signing-port conventions (structure only) | `Signing/Contracts` |
| `iyanmahbub/SofuTest` | GPL-3.0 | Same-author baseline: test layout conventions | `KagiStoreKit/Tests` |
| `Nyasami/Ksign` | GPL-3.0 | Audit only: zsign-lineage wrapper; no code taken (third-party signer excluded) | — |
| `korboybeats/KorSign` | GPL-3.0 | Audit only: zsign-lineage wrapper; no code taken | — |
| `Ventspew/DefianceSign` | GPL-3.0 | Audit only: zsign-lineage wrapper; no code taken | — |
| `NuzProjects/Quill` | GPL-3.0 | Store-shell structure ideas (information architecture only) | — |
| `NexSideloading/NexStore` | GPL-3.0 | Store/catalog structure ideas | — |
| `altstoreio/AltStore` | AGPL-3.0 | Feature ideas: refresh scheduling, source model, update UX. No code | earlier feature waves |
| `SideStore/SideStore` | AGPL-3.0 | Feature ideas: pairing diagnostics, refresh UX. No code | earlier feature waves |
| `LiveContainer/LiveContainer` | AGPL-3.0 | Container/launch ideas; container subsystem is planned, not yet present | planned `Containers/` |
| `dylldev/wax-signer` | Apache-2.0 | ZIP64 archive-handling reference for the IPA archive layer | `IPA/Archive` |
| `huzaifah1530-bot/SideKick` | no license | Ideas only (unlicensed upstream) | — |
| `lungustefan/MultiStore` | AGPL-3.0 | Multi-account session ideas | `Accounts/Sessions` |
| `illixion/Apparition` | MIT | JIT activation ideas | planned `JIT/Activation` |
| `Mesutcydev/ForgeSign-iOS` | no license | Ideas only (unlicensed upstream) | — |
| `xsxs18-dev/SwiftIPA` | MIT | IPA metadata parsing ideas | `IPA/Inspection` |

## Report-only skips

| Repository | Reason |
|---|---|
| `AhmedBafkir/DLiPA` | Contains no Swift sources — nothing portable into a Swift target |
| `clamation/feather` | Unreachable during this run (repository removed upstream) |
| `yodaluca23/Feather-Installer` | Empty repository — no working-tree content |
| `username252510/Purple-Installer` | Empty repository — no working-tree content |
| Store-shell references behind the legacy-token guard | Non-Swift or excluded by repository guard policy; audited during initial assembly, named in the run report only |

## Not taken, on purpose

- **zsign / ZsignC and every vendored signer** — third-party runtimes are
  excluded by policy; signers are first-party.
- **Anisette runtimes, relay servers, analytics, trackers** — none ship.
- **AI/ML features or naming** — none exist; `scripts/check_repo.py`
  fails the build on AI-era identifiers.
