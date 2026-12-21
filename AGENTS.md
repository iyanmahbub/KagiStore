# Engineering guidance

## Boundaries and ownership

- `KagiStore` owns SwiftUI, app state, and composition. `KagiStoreKit` owns reusable domain logic and platform services; it must not import UI frameworks.
- Construct production services in the app composition root. Keep one authoritative install queue and avoid parallel stores, engines, servers, or feature modules.
- Keep existing public app flows and security policies intact. Fail closed on authorization, account ownership, signing validation, archive traversal, and executable inspection.
- Keep credentials and private key material out of logs, URLs, source fixtures, and persisted job requests.

## Swift and concurrency

- Use Swift 6 language mode and complete strict-concurrency checking. Prefer structured tasks and explicit actor isolation; do not detach work unless the operation is bounded, independently owned, and cancellation-safe.
- Avoid force casts, force unwraps, hidden error fallbacks, and unchecked sendability without a documented invariant. Report recovery and cleanup failures when they affect correctness.
- Preserve atomic writes, rollback behavior, symlink checks, nested Mach-O inspection, and default-deny authorization.

## Tests and validation

- Add focused regression tests for behavior and failure paths. Never skip, weaken, or delete a failing test to obtain a green build.
- Run `scripts/preflight.sh`, `scripts/format-check.sh --staged`, `scripts/lint.sh --staged`, and `scripts/test.sh` as appropriate. On macOS, also generate the Xcode project and run simulator build/tests before reporting them as verified.
- Do not claim simulator or physical-device checks passed unless they actually ran.

## Dependencies and repository changes

- Prefer Apple frameworks and existing first-party package targets. Add dependencies only when the package boundary and licensing are clear.
- Do not add internal status documents, roadmaps, generated artifacts, secrets, or unrelated documentation. Keep changes on the active branch; inspect the diff and run `git diff --check` before committing. Never rewrite unrelated history or force-push.
