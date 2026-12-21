# Security Policy

## Supported versions

Security fixes land on the default branch and are shipped in the next tagged
release. Older releases are not patched.

## Reporting a vulnerability

Please **do not** open a public issue for vulnerabilities. Use GitHub's
private vulnerability reporting for this repository, or contact the
maintainers through a private channel linked from the repository profile.

Include:

- The affected component (app, signing engine, website, CI workflow).
- Steps to reproduce, or a proof of concept.
- The impact you believe it has for users (for example: credential exposure,
  signature bypass, malicious package execution).

You will get an acknowledgement within a few working days and an update once
the issue is triaged. With your permission, credit is given in the release
notes.

## Scope

In scope:

- The KagiStore app, its signing and install pipelines, and everything
  published from this repository's `docs/website/` directory.
- CI and release workflows that produce published artifacts.

Out of scope:

- Vulnerabilities in Apple's operating systems or developer services.
- Third-party anisette servers, source repositories, or relay endpoints you
  configure yourself; report those to their operators.

## Responsible disclosure

We ask for a reasonable embargo so a fix can ship before details are public.
We are glad to coordinate a public disclosure date with you.
