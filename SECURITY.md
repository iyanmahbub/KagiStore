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

## Remote source networking

Production HTTP clients use the pinned public-internet transport. It resolves each
hostname once per request hop, rejects the whole answer set if any IPv4/IPv6
address is prohibited or special-use, classifies IPv4-mapped/NAT64 addresses by
their embedded IPv4 destination, and connects to the selected numeric address
directly. HTTPS sends the original hostname as SNI and applies an
explicit hostname certificate policy. Redirects are handled manually, with a
fresh resolution and address check at every hop; downgrade, loops, excessive
hops, and cross-origin credential headers are rejected. DNS is bounded to two
active system resolver operations and 32 outstanding operations. POSIX
`getaddrinfo` cannot reliably interrupt a lookup already running; cancellation
stops awaiting it and cancels queued work, but an active lookup can occupy a
resolver slot until the OS resolver returns. Requests and connections have
timeouts, and cancellation closes active connections.

The secure transport is HTTP/1.1 over Network.framework on supported Apple
platforms. It does not inherit URLSession's cookie jar, HTTP cache, or configured
proxy behavior; source ETag/Last-Modified handling and request headers remain
explicit in the app. Builds without Network.framework fail closed for
public-internet requests. An internal URLProtocol-only initializer remains for
deterministic tests; it does not provide DNS pinning and is not available to
production app call sites.

## Responsible disclosure

We ask for a reasonable embargo so a fix can ship before details are public.
We are glad to coordinate a public disclosure date with you.
