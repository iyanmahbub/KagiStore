# Apps

The Apps subsystem owns the app-facing side of the kit. `Extensions/`
models and modifies embedded app-extension bundles inside an IPA
(manifests, Info.plist edits, compatibility checks); it is not the
root `Extensions/` target folder — see
`docs/Engineering/SubsystemBoundaries.md`.
