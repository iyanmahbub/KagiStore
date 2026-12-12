# KagiStore GitHub Actions workflows

The repository keeps seven separately scoped workflows. All have descriptive Actions UI names, ref-scoped concurrency, and `workflow_dispatch`; branch push and PR triggers accept any branch. Release publication remains guarded by tag or explicit full-pipeline dispatch rules.

| File | Actions UI name | Responsibilities |
|---|---|---|
| `kagistore-ci.yml` | KagiStore CI | One direct `macos-15` job: cache, setup, icon/project generation, SwiftLint, package and simulator tests, unsigned Dev archive/IPA, and artifact upload. |
| `nightly-beta.yml` | Nightly & Beta Release | Guarded prerelease builds, checksums, release notes/feed generation, publishing, Pages overlay, and canary verification. Branch pushes are acknowledged but never publish. |
| `stable-release.yml` | Stable Release | Guarded `vMAJOR.MINOR.PATCH` publishing, integrity metadata, and stable Pages overlay. Branch pushes are acknowledged but never publish. |
| `qa-and-monitors.yml` | E2E QA & Anisette Monitor | iPhone/iPad E2E evidence and visual gallery on non-doc pushes or manual dispatch; scheduled endpoint discovery and manifest publishing. |
| `pr-automation.yml` | PR & Dependabot Auto-Merge | Labeled ready-to-merge PR validation/squash and guarded Dependabot approval/merge. |
| `issueops-and-repair.yml` | IssueOps & CI Repair | Authorized comment commands and bounded diagnostics/repair after eligible failed CI runs. |
| `maintenance.yml` | Scheduled Maintenance | Weekly removal of unexpired workflow artifacts older than 14 days. |

## Direct CI pipeline

`kagistore-ci.yml` runs the same linear build on every push branch, PR branch, or manual ref. It restores SwiftPM, `KagiStoreCore/.build`, and DerivedData caches; installs XcodeGen and SwiftLint; runs `make setup`; generates Dev icons and the Xcode project; auto-fixes and checks SwiftLint; runs `scripts/ci-preflight.py` and KagiStoreCore tests; runs the simulator helper that discovers an available iPhone UDID and executes `xcodebuild test` with retry/diagnostic support; archives with signing disabled and `arm64`; packages/verifies `KagiStore-Dev.ipa`; and uploads it as a seven-day artifact. The job has no dependency on a merge into `main`.

The dispatch UI retains shared `channel`, `action_mode`, `skip_tests`, and `bust_cache` fields. This direct CI workflow always runs the full test pipeline and emits a Dev IPA; the cache-bust field skips cache restoration. Other workflows retain task-specific selectors alongside the common controls.

## Releases and operational safety

- Stable releases require a versioned `vMAJOR.MINOR.PATCH` tag reachable from `main`.
- Prerelease publication uses matching Nightly/Dev/Beta/RC tags or guarded manual full-pipeline dispatch; branch pushes alone never publish or create tags.
- Release jobs preserve checksum, release-note, OTA/feed, Pages-overlay, canary, and artifact telemetry behavior.
- Third-party Actions are pinned to verified SHAs with compatible v4/v5/v2 major comments. Build checkpoints remain keyed to source and dependency inputs.
- `issueops-and-repair.yml` accepts `/build [auto|test|dev|nightly|beta|rc|stable]`, `/reset-cache`, `/repair`, and `/generate-tests` only from authorized `OWNER` or `COLLABORATOR` comment authors. Repair remains bounded and provider-assisted suggestions remain opt-in; generated code is not automatically applied.

No workflow changes the repository's default branch. Protected release and merge operations retain their task-specific eligibility checks.
