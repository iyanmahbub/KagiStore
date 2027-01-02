# Phase 5 — Storefront and Source Ecosystem Evidence

**Status:** source-level implementation complete; runtime validation remains outstanding.
**Branch:** `arena/a12cfe26-kagistore`
**Scope:** native source management, safe feed ingestion, merged app discovery, storefront projections, and the existing installation handoff. No third-party application UI or implementation code is ported.

## Implemented capabilities

| Area | Implementation evidence | Status |
| --- | --- | --- |
| Source lifecycle | `KagiStore/App/State/SourceStore.swift`; `SourcesView.swift`; `SourceAddSheet.swift`; `SourceEditorSheet.swift` | Add, validate, edit, enable/disable, favorite, reorder, remove, import/export and backup/restore |
| Discovery | `KagiStoreKit/Sources/Sources/Providers/GitHubRepository.swift`; `SourceClient.swift`; `SourceDiscoveryView.swift` | GitHub repository search is an untrusted discovery index; candidate feeds require explicit validation and confirmation |
| Feed compatibility | `SourceManifestParser.swift`; `AlternateSourceParser.swift`; `SourceEndpointResolver.swift`; `SourceListCodec.swift` | Supported feed dialects and repository URL resolution are normalized into native models |
| Network security | `SSRFProtectedHTTPClient.swift`; `SourceURLIdentity` in `SourceDiscovery.swift`; `SourceJSONDocumentSafety.swift` | HTTPS source policy, DNS pinning, public-address checks, redirect validation, response/document bounds and URL identity checks |
| Source integrity | `SourceReadiness.swift`; download integrity policy and existing download queue | Per-source SHA-256 coverage is surfaced; archive bytes are checked against the feed-declared digest before acceptance |
| Refresh and recovery | `SourceClient.swift`; `SourceRefreshSchedule.swift`; `SourceStore.swift` | Conditional requests, disk cache, offline fallback, request coalescing, host concurrency limits, per-source errors and change summaries |
| Catalog aggregation | `SourceCatalog.swift`; `SourceCatalogBuilder.swift`; `SourceCatalogEditorial.swift` | Bundle-ID deduplication, version/publication provenance, category/developer/release-track indexes and editorial projections |
| Search and browse | `SourceCatalogSearchService.swift`; `KagiStore/Features/Search/`; `RepositoryBrowseModel.swift` | Store catalog search, filters, recent queries, suggestions and source-aware browse |
| Storefront | `TodayView.swift`; `GamesCatalogView.swift`; `AppsCatalogView.swift`; `StorefrontSections.swift` | Data-driven Today, Games and Apps shelves, charts, categories, publisher collections, recent updates and empty/error states |
| App detail and handoff | `AppDetailsView.swift`; `InstallDelivery.swift`; existing download/install coordinators | Exact source publication selection and provenance are carried into the established download/install workflow |

## Security hardening in this unit

`GitHubRepository` previously derived a repository slug from the URL path without requiring the URL host to be GitHub. A foreign URL such as `https://foreign.example/owner/repo` could therefore be interpreted as a GitHub repository.

The parser now:
- accepts absolute links only over HTTPS on exactly `github.com` or `api.github.com`;
- rejects user-info, explicit ports, query strings, fragments and percent-encoded path ambiguity;
- accepts only repository-page/releases-page paths or the corresponding releases API path;
- retains the explicit `owner/name` shorthand; and
- has regression cases for canonical and rejected forms in `SourceDiscoveryTests.swift`.

## Trust and compatibility boundary

- GitHub search results are not endorsements and are never added automatically.
- A feed's SHA-256 is a publisher-provided integrity claim. Matching the bytes to that digest proves consistency with the feed, not publisher identity or benevolence.
- A source without a usable digest is visibly classified and its archive is refused by the default integrity policy unless the user's separately governed per-source policy permits it.
- Source validation is not malware analysis. App installation remains subject to the existing package inspection, signing and installation gates.
- Feed refresh does not grant a source permission to execute code.

## Validation record

Source-level checks performed in this remote repository session confirmed:
- the GitHub URL scheme/host allowlist and URL-decoration rejection are present;
- regression cases cover a foreign host, non-HTTPS URL, user-info, explicit port, query, fragment and unsupported path;
- the source manager, feed parser, catalog builder, source readiness, storefront views and app-detail handoff files exist on the implementation branch;
- the PR head matches the branch head after the changes.

The repository contains XCTest and Python regression coverage for source parsing, discovery, source persistence, source refresh, SSRF policy, catalog aggregation, storefront states and UI projections. **Those test suites were not executed in this session.** No Swift/Xcode build, XCTest run, Python suite run, GitHub Actions run or physical-device test is claimed.

## Remaining external validation

1. Run Swift build and the complete XCTest suite on an Xcode-capable runner.
2. Run the repository's Python preflight and script tests.
3. Exercise source add/edit/remove/restore, refresh/offline fallback, duplicate app publications, hash mismatch refusal and app-detail-to-install handoff on supported iOS devices.
4. Verify live DNS/redirect handling against representative public feeds and hostile redirect fixtures.
5. Review publisher identity/signature requirements separately before introducing any stronger “trusted publisher” label.

Phase 5 is marked complete at source level only. The above validation gates remain open and must not be represented as passed.
