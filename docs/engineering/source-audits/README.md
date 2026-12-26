# Source audits

These are audits of four external projects, written to answer one question per
feature: *what would have to exist in KagiStore for the same thing to work here,
and what evidence do we have that the source project's version does work?*

They are not a licence to copy. Three of the four projects forbid reuse; see
`../source-provenance-index.md` and each audit's licensing section. The audits
exist so that behaviour, protocol boundaries and failure modes can be understood
and then implemented independently, with the unknowns written down instead of
guessed.

## Evidence labels used throughout

| Label | Meaning |
|---|---|
| **[OBS]** | Observed directly in the source at the pinned commit: a file, a symbol, a call, a test. |
| **[DOC]** | Stated by the project's own documentation or a module docstring. Reported as the project's claim, not verified by execution. |
| **[SPEC]** | Public specification, RFC or vendor documentation. |
| **[INF]** | My inference from the above. Explicitly not a fact about the code. |
| **[UNK]** | Could not be established from permitted material. The audit says what evidence would settle it. |

Nothing in these documents was produced by running the audited software: none of
the four projects was built or executed. Every "it connects", "it installs" or "it
serves JIT" in the source is therefore **[DOC]** or **[OBS]**-at-the-call-site,
never observed behaviour, and no KagiStore feature is marked device-verified on
the strength of it.

## Exact commits

Each audit was written against a tree whose tarball was re-downloaded from
`codeload.github.com` at the commit below and whose SHA-256 was compared with the
stored copy at inspection time.

| Audit | Repository | Commit | Tarball SHA-256 verified |
|---|---|---|---|
| [BariStore](baristore-technical-audit.md) | `barismd/BariStore` | `2fd0900a4e363a0556179a7af061876d6e8e6f2f` | yes |
| [SideInstaller](sideinstaller-technical-audit.md) | `FrizzleM/SideInstaller` | `1ee5ae6ee0964a79d7427559a81465ff8bdf9a2f` | yes |
| [AltLoad](altload-technical-audit.md) | `mirazbakis/AltLoad` | `1282eb48d5342766f497f9b61b69d51ae79f2507` | yes |
| [iLoaderX](iloaderx-technical-audit.md) | `iamgasgass/iLoaderX` | `51e0aa8337bc26f3119b8a021b49a824a249a6f4` | yes |
| [Comparison](cross-repository-feature-comparison.md) | all four | as above | — |

## What these audits changed in KagiStore

At the time of writing, no KagiStore code derives from any of them. The one item
carried over in substance is a *contract* — anisette endpoint validation and the
one-identity-per-(server, client-info) rule — reimplemented from the documented
behaviour in `docs/website/data/anisette.json` and `scripts/check_site_data.py`.

The audits identify what could be built next without a device (parsers, state
machines, validation) and what cannot be finished here (anything whose last step
is a handshake with real hardware).
