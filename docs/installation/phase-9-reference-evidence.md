# Phase 9 — Website ecosystem implementation evidence

Date: 2026-12-31  
Branch: `arena/a12cfe26-kagistore`

## Existing website implementation retained

The branch already contains a complete static website ecosystem built around `docs/website/build.py`, the installation-method registry, release metadata and the same capability contract used by the app. Phase 9 extends and verifies that system; it does not introduce a second site or a separate source of truth.

- **Product and documentation surface:** generated overview, app/game catalogue, collections, sources, release notes, compatibility, capabilities, security, signing, certificates, devices, Library, diagnostics, troubleshooting, FAQ and support pages.
- **Installation journey:** registry-driven installation centre and wizard, first-install and subsequent-install routes, route-specific prerequisites, ordered steps, expected outcomes, refusal reasons, recovery guidance and computer-assisted/on-device handoff pages.
- **Release and download trust:** release metadata is the single publication source; package metadata and SHA-256 are measured by the publisher; the website, OTA manifest and AltStore-compatible feed expose an installable version only when the release record marks a valid artifact verified.
- **PWA and offline behavior:** web manifest, generated service worker, cache-first page/assets, network-first mutable release/source data, offline overview fallback, and cache naming derived from generated site content.
- **SEO and navigation:** generated canonical URLs, Open Graph/Twitter metadata, sitemap, robots file, page search index, section navigation, skip links and shared page shell.
- **Bootstrap distribution:** the website copies of shell/Python/JavaScript bootstrap scripts are generated from `scripts/bootstrap`, with tests to prevent drift.
- **Internationalization and appearance:** English/Bengali interface toggle, broader language selector with explicit English fallback, local browser preference, light/dark appearance and responsive site styling.
- **Security and privacy:** restrictive CSP meta policy, same-origin scripts/styles, local browser tools, no analytics/tracking cookies, no form backend, and no KagiStore-operated credential server.

## New Phase 9 integration gate

Added `scripts/tests/test_phase9_website_ecosystem.py` and wired it into the Pages validation workflow. It checks the published website as one integrated artifact:

1. Every generated page/data/PWA artifact matches the builder output committed to the site.
2. Every published page is represented in the search index and sitemap; the 404 page is excluded.
3. The service-worker cache digest is derived from the current generated site.
4. Served bootstrap scripts match the repository-owned source scripts.
5. Every installation method has an explanatory page and an install-centre record.
6. Unverified releases cannot leak into the app feeds or OTA manifest as installable versions.
7. The existing website validation layers accept the committed tree.
8. The artifact gate rejects parent-directory escapes, symlinked files and links that resolve through a symlink, so uploaded Pages content cannot resolve outside the checked site tree.

This closes the integration-test discoverability gap: the Pages workflow now runs the Phase 9 cross-artifact test alongside the focused installation/release tests.

## Pages regression-test discovery hardening

The Pages workflow previously named `test_check_pages_artifacts.py`, but the actual artifact-gate test module is `test_pages_artifacts.py`. The workflow now invokes the real module. `test_pages_workflow.py` also checks that every explicit filename pattern in the workflow's regression-test loop matches at least one committed test file, preventing another silent unittest discovery skip.

## Artifact-boundary hardening

The Pages artifact checker now rejects symbolic links anywhere in the published tree and rejects local links whose resolved targets escape the website root or pass through a symlink. Dedicated negative regression cases cover parent-directory traversal, direct symlink publication and an internal symlink pointing outside the site. The new artifact-check test module is included in the Pages workflow test sequence.

## Validation boundary

- The new test suite is authored and wired into the Pages workflow; it has not been executed in this GitHub-only session.
- No Pages deployment, browser accessibility review, real-device PWA install/offline test, release rehearsal with a signed IPA, or Apple service test is claimed.
- The current release registry contains no verified IPA. Therefore the site correctly exposes no downloadable KagiStore IPA or OTA install item until a signed package passes the release publisher's verification gate.
- GitHub Pages environment settings and deployment status are controlled by repository settings and must be observed in an actual Actions run; the workflow cannot claim a deployment merely because it is configured.

## Phase 9 source-level status

The website ecosystem and its release/install data contracts are implemented in the branch. The new cross-artifact integration gate is part of the Pages workflow. This is a source-level implementation status, not a claim of successful Actions execution or live production deployment.
