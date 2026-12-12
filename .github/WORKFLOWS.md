# CI and release workflow guide

## Continuous integration

`kagistore-ci.yml` uses `dorny/paths-filter` before selecting runners:

- Documentation and website-only changes run JSON/site validation on Ubuntu. GitHub Pages deployment is attempted only for the default branch or an explicit manual deploy; PRs validate but never publish. A disabled Pages configuration is a warning, not a release failure.
- `KagiStoreCore/**` changes run `swift test --package-path KagiStoreCore --parallel` on macOS. Core-only changes do not create an IPA; IPA packaging is limited to app-impacting CI changes or an explicit release/build dispatch.
- App, widget, share, project, and configuration changes run core tests, simulator tests (including a `kagistore://` launch smoke check), and unsigned IPA packaging as independent jobs. The simulator helper selects a currently installed iPhone UDID at runtime (preferring booted/newest), disables parallel simulator clones, caps Xcode builds and SwiftPM tests to two workers, and retries once after a bounded test timeout while resetting simulator state and DerivedData. Failure summaries include bounded compiler/test log diagnostics.
- Credential, plist, localization, and asset-catalog checks run as a fast Linux preflight. `.lproj` resources are optional; when present they are checked for non-empty strings resources.

Each workflow has the same manual selectors: `channel` (`auto`, `dev`, `nightly`, `beta`, `rc`, `stable`), `action_mode`, `bump_version`, `enable_ai_autofix`, and `bust_cache`; workflows also expose `skip_tests` and `deploy_website` where relevant. The common fields are provided on operational workflows for a consistent dispatch UI; some are intentionally informational there. `bump_version` never edits a version automatically. The stable and prerelease workflows publish only in `full-pipeline` mode. `ai-repair-only` and `disaster-recovery` are rejected explicitly until their write behavior is implemented and reviewed.

## Auto-heal and checkpoints

On trusted non-release branch pushes, CI runs `.swiftlint.yml`-configured `swiftlint --fix`, regenerates XcodeGen output with `make generate`, resolves SwiftPM, and validates assets/plists. Tracked repairs are committed as `chore(ci): auto-fix lint and sync project [skip ci]` and the downstream jobs check out that exact commit. Pull requests never receive write credentials or auto-commits. Tagged release sources remain immutable; local-only repairs are discarded for tag builds. If a same-repository push to a non-release branch fails CI, `ci-repair.yml` can apply the existing bounded Swift diagnostic helper from a trusted default-branch checkout, commit only Swift source repairs, and explicitly dispatch a fresh verification run. It stops after two consecutive repair commits. Deterministic import repair works without an external model; provider calls are opt-in only when repository variable `ENABLE_CI_AI_REPAIR=true` and `GEMINI_API_KEY` or `OPENAI_API_KEY` is configured. Fork PRs, tags, `main`, and `arena/**` are excluded.

The signed-code inputs are not part of these jobs: OpenSSL and ElleKit source artifacts are checked into `KagiStoreCore/Dependencies`, zsign is built from `KagiStoreCore/Sources`, and TLS certificates/private keys remain optional local-only inputs. `make setup` skips optional ElleKit staging in CI if the verified archive is unavailable and never requires a signing certificate for package tests or unsigned builds. SwiftPM output, DerivedData, and the unsigned Test archive use source/lockfile-keyed Actions caches. `bust_cache` selects a run-specific cache key. Cache restoration is best-effort, not a durable checkpoint guarantee; a failed GitHub Actions job rerun skips successful jobs where possible, but steps inside a failed job may run again. Cache retention/eviction and archive size are controlled by GitHub.

Install optional local hooks with `scripts/install-git-hooks.sh`. They perform staged-file secret/whitespace checks only; they are not a security boundary and CI must remain required.

## Release train

- `vMAJOR.MINOR.PATCH` tags publish Stable only when the tagged commit is reachable from `main`.
- `-beta` and `-rc` tags publish prereleases.
- Nightly and Dev rolling prereleases are updated only by explicit tag pushes or deliberate full-pipeline dispatches. There are no branch-push or scheduled release triggers; automation never promotes branches or creates tags on its own.
- `scripts/generate-changelog.sh`, `scripts/collect-checksum-sources.sh`, and `scripts/update-repo.sh` generate and validate `RELEASE_NOTES.md`, `SHA256SUMS.txt`, the OTA plist, `app-repo.json`, and `checksums.json`. Existing feed formats remain unchanged. Pages overlays are serialized and skipped with a warning when Pages is disabled.
- IPA payload validation checks ZIP integrity, `Info.plist` metadata, and an `arm64` executable slice. Packages are unsigned; CI does not claim an App Store signing/notarization result.
- Telegram delivery remains optional via `TELEGRAM_BOT_TOKEN` and `TELEGRAM_CHAT_ID`. An optional HTTPS webhook can be configured with `NOTIFY_WEBHOOK_URL`.

Third-party Actions are pinned to verified commit SHAs, with the upstream major version retained in a YAML comment. Update pins deliberately and review upstream release notes before changing them.

## Guarded IssueOps

`issueops.yml` accepts commands only from GitHub comment authors associated as `OWNER` or `COLLABORATOR`:

- `/build [auto|dev|nightly|beta|rc|stable]` dispatches an unsigned build against the repository default branch, not arbitrary PR-head code.
- `/reset-cache` dispatches a cache-busted CI run.
- `/repair` and `/generate-tests` can request an advisory, read-only suggestion through GitHub Models when `GITHUB_MODELS_TOKEN` and an HTTPS `GITHUB_MODELS_ENDPOINT` on `models.github.ai` are configured. The issue text is treated as untrusted input; no model-generated code is applied or committed. Without a token, the command responds that the optional helper was skipped.

Release creation from branch pushes or timers, issue solving, branch promotion, kill-switch mutation, time-travel rebuilds, AI-authored PRs, and autonomous rollback are deliberately not enabled. Prerelease/stable publishing occurs only after an explicit tag push or a deliberate full-pipeline dispatch. Release jobs now add a download link and exact IPA-size telemetry to the run summary, and after a Pages deployment they retry HTTP/TLS feed checks and compare the published checksum record with the built IPA digest. A failed canary fails the workflow for operator follow-up; it does not roll back or replace a release. Broad iOS device matrices, SBOM/provenance attestations, a signed transparency ledger, automated GPL dependency adjudication, size-regression baselines/alerts, and QR/install report generation are not yet implemented; they require explicit supply-chain/deployment policy and hosted-runner validation before being advertised as release guarantees.
