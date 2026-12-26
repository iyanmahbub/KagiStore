# Dependency rules

Enforced by tooling where possible, by review where not.

## Allowed

- App target → `KagiStoreKit` (and only its public API; the app never imports a
  subsystem's internal types).
- Department → `Shared`, `SystemServices`, `DesignSystem` (Kit side), and its own
  subdirectories.
- Department → another department's **public models only**, when the relationship is
  genuinely one-directional (installation consumes device authorization; storefront
  consumes package metadata).

## Forbidden

- Cycles between departments, in any form, including through `Jobs`.
- A department reading another department's persisted state directly instead of going
  through the owner's API.
- Feature logic in `Shared/`, `SystemServices/` or `DesignSystem/`.
- New subsystem directories without updating `scripts/check_repo.py`: it rejects unknown
  subsystems by design, so a folder cannot appear silently.
- Retired external identifiers anywhere outside `docs/engineering/**` — the check hashes
  those tokens precisely so a source name cannot leak into shipping product files. Point
  product comments at these documents instead.

## How this is checked today

- `python3 scripts/check_repo.py check_tokens` — banned identifiers, subsystem
  membership, header shape.
- `python3 scripts/rebrand.py --check` — header consistency across targets.
- `python3 scripts/swift_syntax.py --strict` — every Swift file parses (grammar only;
  this is not compilation).
- `python3 -m unittest discover -s scripts/tests` — the repository's own check tests.

## When splitting into more SwiftPM targets

Prerequisites, in order: a toolchain in CI, a green build of the current single target,
then one extraction at a time with the app's public-API usage as the contract. The
candidate order is `Shared`/`SystemServices` first (no feature state), then
`Devices`, then `Installation`. Splitting earlier produces unverifiable build graphs,
which is worse than documented boundaries.
