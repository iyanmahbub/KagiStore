# Active security and regression gates

Last reconciled against the current KagiStore source tree: 2026-12-18. This is a concise set of invariants and known verification limits; it replaces the older milestone checklist and does not claim completion.

## License and provenance

- The selected-14 repository pins, root licenses, source links, reviewed-path boundaries, and nested-license caveats are maintained in [`source-provenance.md`](sources/source-provenance.md). That register is the authority for attribution and reuse status.
- The selected set includes GPL-3.0 sources, MIT BariStore, and source-available/custom-restricted SideInstaller, iLoaderX, and AltLoad. Treat their nested/vendored dependencies separately. Do not copy custom/source-available code without permission; do not introduce code from unlicensed or incompatible sources. A source's root license does not clear its dependencies.
- KagiStore is GPL-3.0. Preserve applicable notices for any permitted future adaptation. The redirect and source-document-boundary work in this continuation is first-party code; no upstream code, test, asset, or dependency was copied.

## Non-negotiable security invariants

- **Apple identity:** native GrandSlam/SRP sign-in is distinct from relay/provider sessions. Never translate a relay token into Apple credentials or transmit Apple passwords/verification codes to an unverified relay. Native Apple session refresh, remote revocation, and team inventory remain unavailable; operations that require those contracts must refuse rather than fabricate success.
- **Signing and provisioning:** preserve CMS authenticity/trust results, profile/team/bundle authorization, certificate expiry and revocation checks, signer capability checks, and post-sign verification. A structural inspection or a local signature check is not Apple-wide trust. Do not broaden signer eligibility or entitlement grants to make a package pass.
- **Secrets:** certificate private keys, Apple session material, pairing records, and authentication tokens stay in their designated Keychain/vault boundaries. Never log or place them in source provenance, search restoration state, or public URLs. Keep relay/provider and native Apple session types separate.
- **Archive and file handling:** keep extraction path/symlink/duplicate/size/CRC checks and staged-output validation. A recoverable archive session is not installable output until its complete tree is revalidated and committed. Path-based filesystem checks do not establish immunity to a hostile same-container race or power loss.
- **Device/install truth:** discovery is not pairing; pairing is not authorization; an OTA or export handoff is not device-confirmed installation. Keep transport capability and authenticated installation checks fail-closed.
- **Network redirects:** HTTPS requests may not downgrade to HTTP. Redirects to another origin must not carry Authorization, proxy authorization, Cookie, or Referer headers. Invalid schemes and redirect userinfo are rejected. Redirect policy does not replace system TLS trust or prove destination ownership.
- **Source data:** untrusted JSON is limited to 16 MiB and 64 nested containers before tree parsing; source downloads use the bounded URLSession method. The source cap is an application safety limit, not the user's package-download size preference.

## Current regression and verification gates

- Run `python3 scripts/check_repo.py`, `python3 scripts/check_website.py`, `python3 scripts/generate_feed.py --check`, and `python3 -m unittest discover -s scripts/tests -v`. These checks do not establish Swift compilation or Apple-platform behavior.
- Run Package tests (`swift test --package-path KagiStoreKit`) and the `KagiStore` Xcode scheme tests on supported macOS/Xcode before merge/release. This Linux environment has no `swift`, `xcodebuild`, or `swiftlint`; no Swift, simulator, device, Keychain, live Apple service, pairing, or install result is claimed here.
- Keep device-dependent results in the real-device validation record. Do not report the unsigned IPA workflow or artifact until implementation pushes are complete and the manual workflow has actually succeeded.

## Open work (not completion claims)

The inventory is now `docs/engineering/implementation/implementation-status.md`, which is
derived from call sites rather than from the existence of a type, and states its own
gaps. Known open risks: source URL/redirect/trust and persistence flows need end-to-end
testing; publication and App Management need Apple-platform UI and recovery coverage; IPA
tooling needs field-to-engine coverage; durable extraction needs real process-kill and
Apple-filesystem validation; signing and device pairing need supported-device acceptance;
and 22 of the 26 named source repositories are not pinned (see
`sources/source-register.md`). The previous machine-readable inventory and the progress log
it referred to were removed in the documentation consolidation because they described a
tree that no longer exists.
