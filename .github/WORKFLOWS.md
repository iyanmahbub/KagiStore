# KagiStore GitHub Actions workflows

The automation is consolidated into seven workflows. Each has a line-one display name, manual dispatch selectors, ref-scoped concurrency, and keeps its original operational jobs. Branch-triggered CI and PR workflows accept all branches; release tags remain explicit.

| File | Actions UI name | Responsibilities |
|---|---|---|
| `kagistore-ci.yml` | KagiStore CI | Path classification, security/metadata preflight, commit hygiene, workflow sync verification, optional brand regeneration, bounded lint/project auto-heal, SwiftPM and dynamic simulator tests, unsigned IPA artifact, and Pages validation/deployment. |
| `nightly-beta.yml` | Nightly & Beta Release | Guarded prerelease builds, checksums, release notes/feed generation, publishing, Pages overlay, and canary verification. Branch pushes are acknowledged but never publish. |
| `stable-release.yml` | Stable Release | Guarded `vMAJOR.MINOR.PATCH` publishing, integrity metadata, and stable Pages overlay. Branch pushes are acknowledged but never publish. |
| `qa-and-monitors.yml` | E2E QA & Anisette Monitor | iPhone/iPad E2E evidence and visual gallery on non-doc pushes or manual dispatch; scheduled endpoint discovery and manifest publishing. |
| `pr-automation.yml` | PR & Dependabot Auto-Merge | Labeled ready-to-merge PR validation/squash and guarded Dependabot approval/merge. |
| `issueops-and-repair.yml` | IssueOps & CI Repair | Authorized comment commands and bounded diagnostics/repair after eligible failed CI runs. |
| `maintenance.yml` | Scheduled Maintenance | Weekly removal of unexpired workflow artifacts older than 14 days. |

## CI behavior and dispatch

`kagistore-ci.yml` classifies changes before selecting work. Docs/website-only changes run Linux JSON/site validation and attempt Pages deployment on any branch push; pull requests validate without publishing. They avoid macOS build jobs. For non-doc changes, every branch push runs lint/project auto-heal, KagiStoreCore tests, dynamic iOS simulator tests, and builds/uploads an unsigned `Dev` IPA. PRs receive tests/builds without write credentials. The simulator helper discovers available devices at runtime, and SwiftPM, DerivedData, and build checkpoints use the shared cache setup.

The seven manual-dispatch forms share `channel` (`auto`, `test`, `dev`, `nightly`, `beta`, `rc`, `stable`), `action_mode`, `skip_tests`, and `bust_cache` selectors. Workflows retain additional task-specific controls such as version bumping, brand overrides, workflow-sync checks, and an optional PR number. Task-specific guards still apply: release publication remains tag/manual-full-pipeline guarded, repair is limited to eligible same-repository failures, and IssueOps is comment-authorized.

The CI auto-heal job runs on every non-doc branch push, including the default branch. It runs `swiftlint --fix`, `make generate`, SwiftPM resolution, and preflight checks, then commits tracked repairs as `chore(ci): auto-fix lint and sync project [skip ci]`; downstream build/test jobs use its exact commit. Pull requests do not receive auto-commits. The separate bounded repair job uses trusted default-branch tooling, applies only safe Swift-source repairs, dispatches a fresh CI verification, and stops after two consecutive repair commits. Provider-assisted suggestions remain opt-in under repository policy and configured secrets.

## Releases and operational safety

- Stable releases require a versioned `vMAJOR.MINOR.PATCH` tag reachable from `main`.
- Prerelease publication uses the configured Nightly/Dev/Beta/RC tags; branch pushes alone never publish or create tags.
- Release jobs preserve checksum, release-note, OTA/feed, Pages-overlay, canary, and artifact telemetry behavior.
- Actions are SHA-pinned with verified compatible v4/v5/v2 major comments. Build checkpoints remain keyed to source and dependency inputs; `bust_cache` requests a run-specific key.
- `issueops-and-repair.yml` accepts `/build [auto|test|dev|nightly|beta|rc|stable]`, `/reset-cache`, `/repair`, and `/generate-tests` only from authorized `OWNER` or `COLLABORATOR` comment authors. AI-based advice is read-only and optional; generated code is never automatically applied.

No workflow changes the repository's default branch. CI uses non-canceling side effects only within their existing guarded jobs; unrelated runs remain isolated by workflow/ref concurrency.
