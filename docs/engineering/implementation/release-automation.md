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

## What has and has not been verified

| Step | Status |
| --- | --- |
| Measurement, recording, refusal, rollback, idempotence | **executed** — 22 tests in `scripts/tests/test_publish_release.py` |
| Site rebuild after publishing, with the real `build.py` | **executed** — 10 pipeline tests in `scripts/tests/test_release_pipeline.py`, against a copied website tree |
| Workflow wiring (triggers, dispatch, deploy, no second writer) | **asserted** by those tests over the workflow files |
| A real GitHub Actions run | **not executed** — no runner here, and no signed archive exists to publish |
| Pages deployment | **not executed** |
