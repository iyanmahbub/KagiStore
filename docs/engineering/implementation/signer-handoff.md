# Signer handoff lifecycle

KagiStore's signer handoff is a package exchange, not an installation API. A package
returned by another signer is treated as untrusted input and is inspected again
before it can be offered for a user-controlled handoff.

## Lifecycle stages

The stage vocabulary is kept identical to `SignerHandoffStage`:

`awaitingSigner, cancelled, failed, handoffCompleted, imported, inspected, outcomeUnknown, readyForHandoff, sentToSigner, signedReturned`

- **imported** — the user selected a source package for the handoff.
- **inspected** — KagiStore inspected the source package and recorded its identity.
- **awaitingSigner** — the user has not yet selected or completed an external signing step.
- **sentToSigner** — the package was handed to the external signer through a supported user-mediated mechanism.
- **signedReturned** — a candidate package was returned to KagiStore; this does not establish that it is valid.
- **readyForHandoff** — the returned package passed KagiStore's independent validation and can be handed to the next user-selected destination.
- **handoffCompleted** — the user-mediated file or share handoff completed; this is not proof that the device installed the package.
- **outcomeUnknown** — the operating system did not provide authoritative evidence of the external action's final outcome.
- **failed** — validation or a supported handoff operation failed.
- **cancelled** — the user cancelled the operation.

No stage claims that an app was installed. iOS does not provide a third-party app with an authoritative installation receipt for these external handoff flows.

## Supported handoff methods

- `shareSheet` — present the system share sheet for a user-selected destination.
- `saveToFiles` — ask the user to save the package through the system document flow.
- `documentPickerReturn` — receive a user-selected package back through the document picker.

KagiStore does not probe undocumented URL schemes, call `canOpenURL`, or claim that a particular external signer is installed.

## Returned-package validation

Every returned package is treated as untrusted and revalidated by `SignerHandoffValidator`.
The validator reuses the app's package inspection service and checks the package identity,
signature verification state, main-bundle coverage and provisioning-profile evidence.
A package that fails validation is rejected; a successful file handoff is not installation evidence.

The store owns the lifecycle and revalidation. The UI only records the user's selected
handoff method and presents the resulting state.
