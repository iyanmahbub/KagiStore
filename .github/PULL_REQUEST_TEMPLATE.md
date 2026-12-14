## Summary

Describe the observable change and why it is needed.

## Impact

- [ ] Core behavior or data format
- [ ] UI or accessibility
- [ ] Signing, pairing, archive, or network safety
- [ ] Branding, build configuration, or rebrand flow
- [ ] Documentation only

## UI and compatibility review

Mark each relevant item or explain why it does not apply.

- [ ] Existing navigation routes and deep links still work
- [ ] Button actions, accessibility identifiers, and keyboard shortcuts are preserved
- [ ] Loading, Loaded, Empty, and Error states are handled
- [ ] Modal requests use the FIFO presentation queue; active signing/install dismissal guards remain
- [ ] Layout adapts to Dynamic Type, increased contrast, and available width

## Safety review

- [ ] Heavy logic and large-file I/O remain outside SwiftUI views
- [ ] `AppConfiguration` remains the source for dynamic app identity and exported names
- [ ] Sensitive values are not logged; diagnostics remain redacted
- [ ] License and `NOTICE` updates are included when required
- [ ] No third-party author headers, unnecessary narrative comments, or `print()` calls were added

## Verification

- [ ] `python3 scripts/ci-preflight.py`
- [ ] `git diff --check`
- [ ] Relevant Core tests, lint, or UI tests run
- [ ] Checks that could not run are identified

**Checks and results:**

Report exact commands and distinguish simulator, device, network, and live-service coverage.

## Release and workflow notes

- [ ] No `[skip ci]` tag was added
- [ ] `preflight-hygiene` precedes `core-test`, which gates archive/simulator work (except manual `build-ipa-only`)
- [ ] Simulator tests follow the UI-change or manual `test-only` gate and honor `skip_tests`
- [ ] No GitHub Actions run was manually dispatched or awaited as part of this change
