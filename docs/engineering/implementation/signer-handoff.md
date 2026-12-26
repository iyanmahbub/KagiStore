# Import → signer → install handoff

This is the workflow for a user who **already has** a legitimate signing app and a signing
identity. It does not create either, and it does not claim to solve the free-account,
no-signer, no-computer case — that boundary is stated at the end.

## The chain, and what each link actually does

| Step | Implemented by | Honest limitation |
| --- | --- | --- |
| Import a package | `IPAInspectionService` via the document picker / share sheet | KagiStore reads archives it is given; it cannot install one itself |
| Inspection and validation | `IPAInspectionReport`: archive entries, duplicate and unsafe paths, Info.plist, embedded profile, code signature, entitlement differences | Inspection is evidence, not an install |
| Signing eligibility | `SigningStore` identities and profiles; `FirstInstallationEvaluator` for installability | No identity, no signature |
| Hand off to a signer | `SignerHandoffMethod`: share sheet, Save to Files | Only OS-level interfaces; no third-party URL scheme is used |
| Signed package returns | document picker → `SignerHandoffValidator.validateReturned` | The signer's claim is not evidence |
| Re-validation | same `IPAInspectionService`, plus bundle/version/build comparison against the outbound record | A mismatch is a refusal, not a warning |
| Installation handoff | the user hands the re-validated package to iOS | KagiStore never sees the result |
| Library and history | `SignerHandoffStage` record with timestamps and failure reasons | No stage claims installation |
| Expiry guidance | `SignerHandoffRecord.expiryGuidance` | The date comes from the returned package's profile; seven days is not assumed |

## Lifecycle stages

awaitingSigner, cancelled, failed, handoffCompleted, imported, inspected, outcomeUnknown, readyForHandoff, sentToSigner, signedReturned

`handoffCompleted` means iOS accepted the package for installation. `outcomeUnknown` is the
honest resting state afterwards: only the Home Screen knows, and only the user can look.
`SignerHandoffStage.isInstallationEvidence` is `false` for every case, and the gate fails the
build if that changes.

Transitions are explicit (`canTransition(to:)`): a package cannot reach `readyForHandoff`
without passing through `signedReturned`, so re-validation cannot be skipped.

## Interfaces: what is used and what is not

Used — both are Apple-documented OS contracts:

- `UIActivityViewController` with the package file. A signing app appears in the share sheet
  when it declares that it opens IPA files; KagiStore does not enumerate or probe for it.
- `UIDocumentPickerViewController` / SwiftUI `fileImporter` to send a package to Files and to
  bring the signed package back.

Not used, and refused by `scripts/check_signer_handoff.py`:

- `canOpenURL`, `UIApplication.shared.open`, `openURL(`, and any `LSApplicationQueriesSchemes`
  entry. No signing app publishes a stable, documented scheme for a third party to call, and a
  probe would answer "is some app installed", which is not the same question as "can it sign
  and install this package".
- Anything that would move Apple credentials or private keys across the app boundary. KagiStore
  hands over a package file; the signer's own credentials never leave it.

**Not re-verified this unit:** no signing app's current documentation was fetched, and no
third-party source tree was re-read. The integration rests only on Apple's own interfaces, so
it does not depend on any vendor's continued behaviour.

## First-installation boundary

Four different questions, kept apart:

1. **KagiStore's own first installation** — `FirstInstallationEvaluator`; needs a computer once
   or a signer already present. Unchanged by this unit.
2. **KagiStore installed, importing another IPA** — this document.
3. **Signing an IPA** — the user's signer does this, with the user's credentials.
4. **Installing a signed IPA** — iOS decides, through the handoff above.

A signer already on an iPhone makes (2)–(4) possible. It is not evidence that (1) is possible
without a signer or a computer, and nothing in this unit claims otherwise.

## Verification

| Layer | Status |
| --- | --- |
| Stage machine, expiry guidance, method vocabulary | Swift tests written (`SignerHandoffTests.swift`), **not compiled** |
| Wiring, interface refusal, validation path | `scripts/check_signer_handoff.py`, executed |
| Import, inspection, signature checks | Pre-existing, executed only as Swift grammar + Python gates |
| Device, Simulator, XCTest, real signer handoff | **Not executed.** No toolchain, device, or signing app is available here |
