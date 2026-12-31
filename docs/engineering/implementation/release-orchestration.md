# Release orchestration

## Source of truth

User-facing release notes are curated in `docs/release-notes/unreleased.json`.
The release workflow renders that file into GitHub Release Markdown and the notes
array consumed by `scripts/publish_release.py`. The technical engineering log in
`CHANGELOG.md` remains separate and is not copied verbatim into user-facing notes.

## Required sequence

1. A version tag starts the release workflow.
2. The workflow validates the stable Swift toolchain and project version.
3. The app is built and packaged as an unsigned IPA.
4. The package is inspected; identity, bundle metadata, signature state and
   deployment target are checked.
5. SHA-256 checksums and the release manifest are generated from the actual IPA.
6. Curated release notes are rendered from the structured JSON source.
7. Release metadata is updated and validated.
8. The GitHub Release is created or updated with the rendered notes and verified assets.
9. The release publication workflow updates the website registry.
10. The Pages deployment runs after publication validation.

The release workflow and publication workflow share a global concurrency group.
Website deployments use a separate serialized Pages group. New releases do not
cancel an active release or deployment.

## Approval configuration

Tag builds select the GitHub Actions environment named `release`; branch
validation dispatches select `validation`. To require human approval before a
tagged release can publish, configure **Settings → Environments → release →
Required reviewers** in the repository. The workflow references the environment,
but repository-level required-reviewer rules must be configured separately.

## Artifact integrity

The IPA checksum and manifest are generated from the packaged file, not inferred
from source metadata. The release registry records the version, build, source
revision, download URL and notes. Publishing must stop if package validation or
metadata validation fails.
