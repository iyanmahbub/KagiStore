# Reference behaviour audit

This document records the independent behaviour inventory used to guide KagiStore implementation. Third-party source code, UI, assets and implementation are not ported into KagiStore. The repository list is a research and provenance index only; KagiStore's implementation remains independently authored with Apple SDKs and system frameworks.

## Repository set reviewed

The audit covered these public projects and their relevant behaviour categories:

- Installation and storefront: BariStore, SideInstaller, AltLoad, iLoaderX.
- Signing and provisioning: RyukSign, Ksign, Feather, KorSign, Odysseus, SignOs, Quill, NexStore, DefianceSign, SayoSign.
- Store and device workflows: AltStore, SideStore, LiveContainer, DLiPA, wax-signer, Apparition, SwiftIPA.

The user's own repositories SofuTest, IyanZign, VexSign and KlyxSign are excluded as feature sources.

## Behavioural gaps and independently implemented areas

- Source feeds preserve publisher identity, exact app/version/link provenance and rotating download URL separation.
- Version compatibility carries both `minOSVersion` and `maxOSVersion`; the latter is publisher metadata and is surfaced as a warning rather than treated as an Apple-enforced install gate.
- Developer Portal operations distinguish session expiry from ordinary refusal. A session-expiry retry is bounded and regenerates machine identity before the retry.
- Development certificate issuance is a separate Developer Portal operation, including the `submitDevelopmentCSR` request path; it is not represented as a completed capability unless the required account and server responses are available.
- Installation transport is evidence-gated. Pairing records alone do not establish an authenticated session, OTA handoff is not device installation confirmation, and the current direct-connection integration remains incomplete.

## Provenance rule

For each reference, the useful output is a behaviour/protocol description, not copied source. Where licensing does not permit reuse, implementation is clean-room. No external repository is treated as a dependency or runtime service.
