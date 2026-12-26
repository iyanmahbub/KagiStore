# Validation status

Exact commands and results, kept current. Dates are when the run happened.

## Run at commit `d6fbdea` (and repeated for each unit after it)

| Command | Result |
| --- | --- |
| `python3 scripts/swift_syntax.py --strict` | 559 files parsed, no errors |
| `python3 scripts/check_repo.py` | `check_repo: OK` |
| `python3 scripts/rebrand.py --check` | OK |
| `python3 -m unittest discover -s scripts/tests` | `Ran 416 tests … OK (skipped=4)` |
| `make check` | `preflight: passed` |
| `git diff --cached --check` | clean |

## Not run, and why

- **Swift compilation** — no `swift`, `swiftc` or `xcodebuild` in this environment.
  Grammar parsing is not compilation and is never reported as such.
- **XCTest** — same reason. Every Swift test in this repository is written but unexecuted,
  including the new `CertificateProviderTests`, `ProfileValidatorTests` and
  `SigningEligibilityGateTests` (33 tests across the three).
- **SwiftPM target validation** — requires a Swift toolchain.
- **Signer handoff** — `scripts/check_signer_handoff.py` runs in `scripts/preflight.sh`:
  the stage vocabulary is complete, a returned package is re-validated rather than trusted,
  no URL-scheme probing or undocumented interface appears in the handoff code, no stage
  claims installation, and the store, view and composition root are actually wired.
- **Installation route consistency** — `scripts/check_installation_routes.py` runs in
  `scripts/preflight.sh`: the app's evaluator and the site registry must name the same
  routes, no first installation may claim to need neither computer nor signer, and the
  evaluator's own first-install classification must match the site's; and the evaluator is
  actually wired into the app — store, composition root, injection, the installation
  screen, and no route identifier re-declared outside the library.
- **Release automation preflight** — `scripts/check_release_automation.py` runs in
  `scripts/preflight.sh`. Its `--remote` mode reports two blockers recorded in
  `implementation/release-automation.md`: the publish workflow is not on the default branch,
  and this token cannot read Actions.
- **Website build/link checks** — run when the website is touched: `build.py`,
  `check_website.py`, `check_site_data.py` and `check_release_metadata.py` all pass with the
  iPhone-only install route registered. An actual install on a phone was not performed.
- **Any device interaction** — no device, no transport implementation, and no permitted
  session mechanism.

## What a green run here would mean

Only that the repository's own invariants hold: no banned identifiers, no unknown
subsystems, consistent headers, and files that a Swift parser accepts. It does not mean the
app builds, and it does not mean any feature works.
