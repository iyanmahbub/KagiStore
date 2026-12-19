# Testing

## Static checks (any platform)

```
python3 scripts/check_repo.py        # layout, naming, imports, boundaries
python3 scripts/check_website.py     # docs/website links and assets
python3 scripts/generate_feed.py --check
python3 -m unittest discover -s scripts/tests
```

`scripts/tests` mirrors every rule group in `check_repo.py`; the
suite fails if a rule regresses or the real repository trips one.

## KagiStoreKit tests (macOS with Xcode)

```
swift test --package-path KagiStoreKit
```

The suite mirrors subsystems under
`KagiStoreKit/Tests/KagiStoreKitTests/` — signing selection,
provisioning matching, IPA archive safety, install pipeline, jobs
lifecycle, sources, configuration.

## App and UI tests (macOS with Xcode)

```
xcodegen generate
xcodebuild test -project KagiStore.xcodeproj -scheme KagiStore \
  -destination 'platform=iOS Simulator,name=iPhone 15'
```

`KagiStoreTests/` covers app-level behavior: deep-link routing, the
three signing backends and selection (Core, Standard, Native,
injection, verification), job lifecycle, and archive path safety.
`KagiStoreUITests/` launches to the tab bar and opens each root tab.
CI runs the same commands on every push.
