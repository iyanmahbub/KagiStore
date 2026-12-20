# Real Device Validation

Static checks and simulator tests cover a lot; the flows below need
a physical iPhone. Run them after changes to signing, provisioning,
installation, or on-device code.

## Before you start

- A developer certificate (`.p12`) and a matching provisioning
  profile imported into the app.
- A device paired through the app (or a pairing record imported).
- A small test IPA you are allowed to resign.

## Checklist

1. **Import** an IPA from Files or the share sheet. Confirm the
   inspection sheet lists the bundle identifier, version, and
   extensions, and that a package with a hostile path is refused.
2. **Signing Mode** — switch between Automatic, Core, Standard, and
   Native in Settings. Sign the test IPA with each mode that the
   capability table allows; confirm the report names the backend and
   the signed app launches on device.
3. **Extension profiles** — sign an app with an `.appex` that has
   its own profile. Remove the extension profile and confirm the run
   fails with the uncovered identifier instead of silently using the
   main profile.
4. **Profile authenticity** — import a profile signed by Apple and
   one with a broken signature; the advisory notice must appear only
   for the broken one, and it must never block a valid import.
5. **Install** over each available method (local server, tunnel,
   paired device). Confirm the activity record and library update
   after install.
6. **Keychain and logs** — export diagnostics; no token, password,
   or private key material may appear in the text.
7. **Widgets** — add the Downloads and Refresh widgets; the refresh
   button reloads timelines and the queue depth matches the app.

## Design language pass (M6)

Run these on an iPad and an iPhone after design-language changes.

1. **iPad split** — on an iPad, Library shows the list column beside
   the detail column; tapping a row swaps the detail without a push;
   Downloads and deep links push inside the list column. Apps and
   Games show the reflowing grid (2–4 columns), and the Sources sheet
   opens as a width-capped side panel rather than a full-screen modal.
2. **Glass bars** — every tab's navigation bar shows the restrained
   translucent material over content, in light and dark appearance.
3. **Reduce Motion** — enable Settings > Accessibility > Motion >
   Reduce Motion: press treatments and tab/row transitions become
   instant, with no spring motion left anywhere.
4. **Dynamic Type** — largest content size: rows, chips, toolbar
   buttons, and detail sections reflow without truncating names or
   clipping controls.
5. **VoiceOver spot check** — Today, an Apps row, a Sources row, and
   the Library toolbar: every control announces a label; the featured
   star reads "Featured"; the failure pill reads the streak.
6. **Contrast** — the palette tokens are unit-checked
   (`ThemeContrastTests`); visually confirm the console log screen in
   light appearance and the Sources row in dark.

## Recording results

Note the device model, iOS version, backend used, and any deviation
from the expected outcome in the release notes for the change that
required this pass.
