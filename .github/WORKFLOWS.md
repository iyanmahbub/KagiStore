# GitHub workflow metadata

Pipeline definitions live in `workflows/` — `ci.yml`, `pages.yml`,
`release.yml`, `publish-release.yml`, and `unsigned-ipa.yml`. Workflow yml
files belong inside `workflows/`, never loose in this folder.

`publish-release.yml` is the release-to-website path: it runs when a release is
published, on a `repository_dispatch` from `release.yml`, or by hand with a tag.
It downloads the release's single `.ipa` asset, measures it with
`scripts/publish_release.py` (the only writer of `releases.json`), rebuilds the
site, commits the change and deploys Pages. It deploys itself because a push made
with `GITHUB_TOKEN` does not start `pages.yml`.
