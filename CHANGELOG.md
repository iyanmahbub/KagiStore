# Changelog

Notable user-facing and operational changes are recorded here. Release artifacts are published through the repository's versioned release workflows; see [`.github/WORKFLOWS.md`](.github/WORKFLOWS.md) for the channel and verification details.

## Unreleased

- Harden pair-verification and TLV handling against malformed or sliced `Data` values.
- Run Core tests before archive and simulator jobs, and isolate CI caches by branch.
- Normalize commit messages locally and in push preflight without retaining attribution trailers.
