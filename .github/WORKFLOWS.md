# GitHub Actions workflows

The repository keeps exactly seven focused workflows. All use descriptive Actions UI names, ref-scoped concurrency, and a manual dispatch path. CI runs for all branch pushes and pull requests; release and simulator-E2E triggers are deliberately narrower.

| File | Actions UI name | Responsibilities |
|---|---|---|
| `kagistore-ci.yml` | KagiStore CI | Ubuntu change detection plus parallel Core tests, conditional simulator/UI tests, and an independent unsigned device-IPA builder. |
| `nightly-beta.yml` | Nightly & Beta Release | Prerelease builds, checksums, release notes/feed generation, publishing, Pages overlay, and canary verification. Tag pushes and manual dispatch only. |
| `stable-release.yml` | Stable Release | Guarded `vMAJOR.MINOR.PATCH` publishing, integrity metadata, and stable Pages overlay. Version-tag pushes and manual dispatch only. |
| `qa-and-monitors.yml` | E2E QA & Anisette Monitor | Simulator E2E evidence only on its daily schedule or manual dispatch; separate endpoint-monitor and site-publishing jobs. |
| `pr-automation.yml` | PR & Dependabot Auto-Merge | Labeled PR validation/squash and guarded Dependabot approval/merge. |
| `issueops-and-repair.yml` | IssueOps & CI Repair | Authorized comment commands, bounded diagnostics/repair, and non-main commit-message hygiene. |
| `maintenance.yml` | Scheduled Maintenance | Weekly removal of workflow artifacts older than 14 days. |

## CI pipeline

`kagistore-ci.yml` computes `build_number`, `docs_only`, and `ui_changed` once in the Ubuntu `detect-changes` job. `preflight-hygiene` is the first validation stage; `core-test` follows it, and archive/simulator work waits for Core tests. The manual `build-ipa-only` path may proceed when Core tests are intentionally skipped. The IPA job archives for generic iOS arm64, packages and verifies the `.ipa`, uploads it, and writes a summary containing the build number, SHA-256, artifact link, scannable QR code, and a 120 MiB warning guard. The default channel is Test, so the uploaded artifact is `KagiStore-Test-Build-<run_number>.ipa` unless a manual run selects another channel. Core, simulator, and IPA caches include the branch name in their save keys; restore prefixes allow reuse from `main` and same-OS builds without colliding on concurrent reservations.

`simulator-test` is available on push/PR runs when UI paths changed, and on manual runs when `skip_tests` is false and either UI paths changed or `action_mode` is `test-only`. It waits for a successful Core test job. `core-test` and `build-ipa` remain automatic on pushes and pull requests; `build-ipa` waits for Core tests except for the explicit manual `build-ipa-only` mode. A manual cache-bust skips cache restoration. Release workflows retain their own test gates. CI does not depend on a merge into `main`.

## Release and operational safety

- `nightly-beta.yml` and `stable-release.yml` have no branch-push trigger. Matching tag pushes and manual dispatch are their only entry points; stable publication additionally requires a versioned tag reachable from `main`.
- `qa-and-monitors.yml` does not run simulator E2E for pushes. E2E runs on the daily schedule and manual dispatch only.
- Release jobs retain checksum, release-note, OTA/feed, Pages-overlay, and post-deploy canary verification. Repository and owner references come from GitHub context rather than hard-coded owner/repository names.
- IssueOps accepts `/build`, `/reset-cache`, `/repair`, and `/generate-tests` only from authorized `OWNER` or `COLLABORATOR` comment authors. Repair runs from the trusted default-branch checkout, verifies the original branch head before pushing, and uses concise one-line Conventional Commit subjects with no body, trailers, or bot footers. If CI still fails immediately after a repair commit, the loop pauses and opens or updates a `ci-failure` issue with diagnostic context.
- After a completed same-repository push run on a non-main branch, the hygiene job checks the latest commit. It amends invalid messages to a single-line Conventional Commit subject, uses `--force-with-lease` against the exact SHA that CI verified, and queues a fresh CI run for the amended commit. It does not rewrite `main` or update a branch that has advanced.

Third-party actions are pinned to reviewed SHAs. Workflows do not rewrite or squash existing project history.
