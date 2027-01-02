# Contributing

Thank you for helping improve KagiStore. Changes should be focused, reviewable, and accompanied by relevant verification.

## Branches and pull requests

- Create a short-lived topic branch from the current default branch.
- Open a pull request with a concise summary, user impact, and checks performed.
- Keep each change focused; update the pull request when review feedback is addressed.
- Do not commit signing credentials, private keys, provisioning profiles, or user data.

## Commits

Install the repository hooks once with `bash scripts/install_git_hooks.sh`.
When you commit without supplying a message, the hook drafts a Conventional
Commit title and a short description from the staged paths. Review and refine
the generated text before committing. The local hook requires a concise body;
CI validates the latest commit subject and rejects generated attribution
trailers. Keep commit messages free of credentials and unrelated metadata.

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

### Swift syntax gate

`make check` parses every Swift source with the `tree-sitter-swift` grammar,
which needs no Xcode. Install the optional grammar once to enable it:

```sh
pip install tree-sitter tree-sitter-swift
make swift-syntax        # --strict: a missing grammar is a failure
```

The gate reports syntax errors and the same top-level type declared twice in one
module. Both are compile errors that no other check detects without a toolchain.
A construct that is valid Swift but that the grammar cannot derive goes in
`scripts/swift_syntax_baseline.json` with a written reason; the entry is reported
as stale as soon as the file parses again, so the list cannot outlive the gap.

The gate is a syntax check, not a type check: a clean run does not mean the
sources compile, and it never replaces `make test`.
