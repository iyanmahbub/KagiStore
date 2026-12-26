# Release automation

How a signed package becomes a download on the website, end to end.

## The chain

1. **Build and upload.** `.github/workflows/release.yml` runs on a `v*` tag: it builds the
   IPA with the configured identity, writes the checksum statement, measures the package with
   `scripts/publish_release.py --from-archive`, uploads the asset to the GitHub release, and
   commits the metadata change.
2. **Publish.** `.github/workflows/publish-release.yml` runs on `release: published`, on a
   `repository_dispatch` named `release-published`, or by hand with a tag. It finds the
   release's single `.ipa` asset, downloads it, measures it and records it. A run started by
   `GITHUB_TOKEN` cannot trigger another workflow's `release` event, so `release.yml`
   dispatches this one after uploading — that is the documented exception and the reason the
   site actually deploys.
3. **Deploy.** The same job rebuilds the site, validates it, commits the changed pages and
   deploys the Pages artifact. It deploys from the job rather than relying on `pages.yml`,
   because a push made with `GITHUB_TOKEN` does not start other workflows either.

## Rules the automation enforces

- **One writer.** `scripts/publish_release.py` is the only code that writes
  `releases.json`. The workflows call it; none of them hand-builds an entry.
- **The package is the authority.** Version and build come from the archive's `Info.plist`;
  a `vX.Y.Z` tag that disagrees is refused.
- **Refuse rather than replace.** An unsigned archive, a foreign bundle identifier, a
  deployment target below the project minimum, a tag mismatch or a URL outside the project's
  hosts all exit non-zero and write nothing, so the last known-good release stays published.
- **Idempotent.** Re-running the same release event produces a byte-identical file; when the
  file does not change, nothing is committed and the deploy still runs.
- **Rollback.** Withdraw one artifact without touching anything else:
  `python3 scripts/publish_release.py --remove-url <url>`; an entry left without a verified
  artifact stops claiming to be verified. A whole release is withdrawn by reverting the
  commit that published it — the generated pages and metadata are both in the repository.

## Preflight and rehearsal

```bash
python3 scripts/check_release_automation.py                 # wiring, in the repository
python3 scripts/check_release_automation.py --remote        # also asks GitHub
python3 scripts/check_release_automation.py --dry-run --ipa build/KagiStore.ipa --tag v1.0.0
```

The preflight refuses a wiring that cannot work: a missing workflow, a `release` trigger
narrowed to another action, a missing `repository_dispatch`, a token permission the job needs,
an asset lookup that does not refuse an ambiguous release, a publisher call without
`--from-archive`/`--tag`/`--channel`/`--url`, a site build that never runs, a deploy placed
before the commit, a missing manual entry point, or a publisher without `--remove-url`. It is
part of `scripts/preflight.sh`, so it runs with the rest of the repository gate.

`--dry-run` is the rehearsal: it measures a package, prints the exact entry it would write,
copies the website, publishes into the copy, builds it and proves the copy is current — and
changes nothing in the repository. The workflow exposes the same rehearsal as
`workflow_dispatch` inputs (`tag`, `dry_run`, `asset_path`), where every writing step and the
deployment are guarded by `if: ${{ !inputs.dry_run }}`.

## Two jobs, because measurement must not wait for a deployment

The publish job measures, records and commits. The deploy job `needs: publish`, carries the
`github-pages` environment and is guarded by `!inputs.dry_run`. Separating them is not
tidiness: while the environment sat on the single job, any protection rule on `github-pages`
would have stopped a rehearsal at the first step, and the rehearsal exists precisely to run
without deploying.

`pages.yml` also deploys on pushes to `dev` now, not only `main`/`master`: the default branch
is `dev`, so a release commit landing there previously would not have reached the site through
that workflow.

## Live state, as measured

`--remote` on this branch reports two blockers, and both are real:

| Finding | Consequence |
| --- | --- |
| `publish-release.yml` is not on the default branch (`dev`) | A `release` event only runs workflows from the default branch, so nothing fires until this branch lands there |
| `GET /repos/{owner}/{repo}/actions/permissions` → **403** | Repository Actions permissions and secrets are unreadable here |
| `gh workflow view publish-release.yml` → **404** | The workflow is not dispatchable: a `workflow_dispatch` can only run a file that exists on the default branch |
| No release exists (`gh release list` → empty) and no `.ipa` exists in the tree | There is no signed package to rehearse with, and none may be invented |

Notes it also reports: default branch is `dev`; Pages `build_type` is `workflow`, which is
consistent with deploying an artifact from a job rather than from a branch source.

## What has and has not been verified

| Step | Status |
| --- | --- |
| Measurement, recording, refusal, rollback, idempotence | **executed** — 22 tests in `scripts/tests/test_publish_release.py` |
| Site rebuild after publishing, with the real `build.py` | **executed** — 10 pipeline tests in `scripts/tests/test_release_pipeline.py`, against a copied website tree |
| Workflow wiring (triggers, dispatch, deploy, no second writer) | **asserted** by those tests over the workflow files |
| Wiring preflight | **executed** — 22 tests break each check in a copy and assert the complaint |
| Rehearsal (`--dry-run`) | **executed** — measures, prints the entry, builds and validates a site copy, leaves the repository untouched |
| A real GitHub Actions run | **not executed** — the workflow is not on the default branch, the token cannot read Actions, and no signed archive exists |
| Pages deployment | **not executed** |
