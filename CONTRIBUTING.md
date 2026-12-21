# Contributing

Thank you for helping improve KagiStore. Changes should be focused, reviewable, and accompanied by relevant verification.

## Branches and pull requests

- Create a short-lived topic branch from the current default branch.
- Open a pull request with a concise summary, user impact, and checks performed.
- Keep each change focused; update the pull request when review feedback is addressed.
- Do not commit signing credentials, private keys, provisioning profiles, or user data.

## Commits

Use a concise imperative subject with a conventional prefix such as `feat:`, `fix:`, `test:`, `chore:`, or `ci:`. Add a brief body only when it explains an important invariant or safety decision. Keep commit messages free of generated attribution metadata.

## Swift conventions

The project uses Swift 6 strict concurrency. Keep values crossing concurrency boundaries `Sendable` where appropriate, isolate UI work to the main actor, and propagate task cancellation. Keep SwiftUI and application composition in `KagiStore`; keep reusable domain logic in `KagiStoreKit`. Preserve existing authoritative stores and queues.

Prefer explicit error handling and safe optional handling. Avoid force unwraps, `try!`, and empty error handlers. Keep public APIs documented and run formatting, lint, and relevant tests before submitting.

## File headers

New first-party Swift files use the standard header below. The repository branding command updates eligible headers. Preserve required license notices and third-party attribution as written.

```swift
//
//  Example.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
```

## Checks

Run `make check` and `make test` when the local toolchain supports them. Include unavailable platform checks in the pull request summary rather than treating them as successful.
