# Active exception — the Core engine is a hybrid

**Status: active, explicit, reversible only by decision.**

## What exists today

`KagiStoreKit/Sources/Signing/Engines/Core/Signing/CoreSigner.swift`
is not a standalone pipeline. It is a thin hybrid:

1. It runs the **deep Native pipeline first** (`NativeSigner`).
2. When that fails **and the request carries no injections**, it falls
   back to the **staged Standard flow** (`StandardSigner`) and returns
   that result with a warning appended (`"Native failed; signed with
   Standard: …"`).
3. When the request *does* carry injections, the Native error is
   **rethrown** — Standard declares no `tweakInjection` capability, so
   a fallback would reject the request anyway. The failure is never
   masked.

Its declared `capabilities` are Native's set (the union — Native
already covers everything Standard declares), so `.core` and
`.automatic` both satisfy deep-verification requests.

The CMS fixed point, profile coverage checks, repack, and both
verifiers live in the two concrete signers; `CoreSigner` re-implements
none of their pipeline.

## Why it is preserved as-is

The hybrid is **working, tested behaviour**. The target contract says
*three engines with `Orchestration` owning selection and controlled
fallback* — the fallback for `.core` currently lives inside
`CoreSigner` itself rather than in a standalone engine. Dismantling,
wrapping, or rewriting it to satisfy the layout rule would change
shipping behaviour for no user-visible gain.

## What must not change until a standalone Core engine is approved

- `CoreSigner`'s Native-first / Standard-fallback control flow and
  its injection guard.
- The capability declaration (`NativeSigner().capabilities`).
- The selection tests that pin it:
  - `KagiStoreTests/SigningTests/NativeSigningTests.swift`
    → `testDeepVerificationRequestResolvesToTheHybrid`
  - `KagiStoreTests/SigningTests/VerificationSigningTests.swift`
    → `testDeepVerificationComesFromNativeAndItsHybrid`
  - `KagiStoreTests/SigningTests/CoreSigningTests.swift`
- `SignerSelector` behaviour: automatic selection resolves deep
  requests to `.core`; explicit choices and fallback rules are
  unchanged.

## Exit condition

The exception is retired only when a **standalone Core engine is
explicitly approved** — a real `Engines/Core/{Preparation, Signing,
Verification}` implementation with its own pipeline, at which point:

1. `CoreSigner` becomes a real engine (or is replaced), and the
   fallback moves into `Signing/Orchestration/` where the target
   contract places controlled fallback.
2. The tests above are rewritten to match the new contract in the
   same change.
3. This file is deleted and the row in
   [README.md](README.md) gap status flips from exception to done.

Until then: **do not touch it to satisfy Rule 2.**

## Where this is also recorded

- [`README.md`](README.md) — gap-status row (`Core engine → exception`)
- [`../Engineering/References.md`](../Engineering/References.md) —
  provenance ledger entry
- [`../ARCHITECTURE.md`](../ARCHITECTURE.md) — signing engines section
