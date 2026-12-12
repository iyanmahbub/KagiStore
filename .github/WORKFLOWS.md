# KagiStore GitHub Actions workflows

The repository keeps seven separately scoped workflows. All have descriptive Actions UI names, ref-scoped concurrency, and `workflow_dispatch`; branch push and PR triggers accept any branch. Release publication remains guarded by tag or explicit full-pipeline dispatch rules.

| File | Actions UI name | Responsibilities |
|---|---|---|
| `kagistore-ci.yml` | KagiStore CI | Ubuntu change detection plus parallel `macos-15` Core tests, conditional simulator/UI tests, and a pure unsigned device-IPA builder. |
| `nightly-beta.yml` | Nightly & Beta Release | Guarded prerelease builds, checksums, release notes/feed generation, publishing, Pages overlay, and canary verification. Branch pushes are acknowledged but never publish. |
| `stable-release.yml` | Stable Release | Guarded `vMAJOR.MINOR.PATCH` publishing, integrity metadata, and stable Pages overlay. Branch pushes are acknowledged but never publish. |
| `qa-and-monitors.yml` | E2E QA & Anisette Monitor | iPhone/iPad E2E evidence and visual gallery on non-doc pushes or manual dispatch; scheduled endpoint discovery and manifest publishing. |
| `pr-automation.yml` | PR & Dependabot Auto-Merge | Labeled ready-to-merge PR validation/squash and guarded Dependabot approval/merge. |
| `issueops-and-repair.yml` | IssueOps & CI Repair | Authorized comment commands and bounded diagnostics/repair after eligible failed CI runs. |
| `maintenance.yml` | Scheduled Maintenance | Weekly removal of unexpired workflow artifacts older than 14 days. |

## Direct CI pipeline

`kagistore-ci.yml` keeps history-dependent work in the Ubuntu `detect-changes` job, which computes `build_number`, `docs_only`, and `ui_changed` once. The three macOS jobs check out shallowly and run in parallel: Core tests, simulator/UI tests only for UI-related changes (or explicit `test-only` dispatch), and a pure device-IPA builder. The IPA job restores its build cache, prepares the Xcode project and channel artwork, archives for generic iOS arm64, packages/verifies the `.ipa`, uploads it, and writes a download card to the Actions summary with the detected build number, SHA-256, artifact link, scannable QR, and a 120 MiB warning guard. Core and simulator checks remain independent parallel CI jobs; release publication separately requires its full test gates. SwiftPM, `KagiStoreCore/.build`, `build/DerivedData`, and Homebrew XcodeGen/SwiftLint paths use stable lockfile/config-based cache keys without per-run IDs. The pipeline has no dependency on a merge into `main`.

The dispatch UI retains shared `channel`, `action_mode`, `skip_tests`, and `bust_cache` fields. `test-only` forces the full simulator suite even without UI-path changes; normal builds avoid duplicate simulator work when UI-related paths are untouched. `skip_tests` skips the parallel test jobs without adding checks back into the IPA builder; release workflows retain their independent test gates. The cache-bust field skips cache restoration. Other workflows retain task-specific selectors alongside the common controls.

## Releases and operational safety

- Stable releases require a versioned `vMAJOR.MINOR.PATCH` tag reachable from `main`.
- Prerelease publication uses matching Nightly/Dev/Beta/RC tags or guarded manual full-pipeline dispatch; branch pushes alone never publish or create tags.
- Release jobs preserve checksum, release-note, OTA/feed, Pages-overlay, and artifact telemetry behavior; post-deploy canaries check the release IPA URL and both JSON feed endpoints with HTTP HEAD requests before validating their checksum contents.
- Third-party Actions are pinned to verified SHAs with compatible v4/v5/v2 major comments. Build checkpoints remain keyed to source and dependency inputs.
- `issueops-and-repair.yml` accepts `/build [auto|test|dev|nightly|beta|rc|stable]`, `/reset-cache`, `/repair`, and `/generate-tests` only from authorized `OWNER` or `COLLABORATOR` comment authors. Repair remains bounded and provider-assisted suggestions remain opt-in; generated code is not automatically applied. A repeated identical failure signature pauses the loop and opens or updates a `ci-failure` issue with the failed commit, job, and diagnostic/crash excerpt.

No workflow changes the repository's default branch. Protected release and merge operations retain their task-specific eligibility checks.
