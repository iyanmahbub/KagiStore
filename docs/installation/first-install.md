# First installation

Everything below assumes the repository has been cloned and Xcode with an iOS 17
or later SDK is installed. Pick one route; do not mix steps from two.

## Route A — TestFlight (recommended for a first install)

Requires: Apple Developer Program membership, a Mac with Xcode, an App Store
Connect app record for `app.kagistore.ios`.

1. Create the app record in App Store Connect with the bundle identifier
   `app.kagistore.ios`.
2. In the repository: `make project` (runs `xcodegen generate`), open
   `KagiStore.xcodeproj`, select the `KagiStore` scheme and **Any iOS Device**,
   then *Product → Archive*.
3. In the Organizer choose *Distribute App → App Store Connect → Upload*.
4. In App Store Connect → TestFlight, add your own Apple ID as an internal
   tester. Internal builds are available as soon as processing finishes.
5. On the iPhone, open the TestFlight app and install KagiStore.

Result: Apple served a build to your device. TestFlight builds expire 90 days
after upload; re-upload to extend access.

## Route B — Xcode run (no membership needed)

Requires: a Mac, a free Apple ID added in Xcode (*Settings → Accounts*).

1. `make project`
2. Open the project, select the `KagiStore` target, *Signing & Capabilities*, and
   choose your personal team. Xcode will register the device and mint a
   development profile.
3. Connect the iPhone, select it as the run destination, and press Run.
4. On first launch iOS refuses the app until you trust the developer: *Settings →
   General → VPN & Device Management → [your Apple ID] → Trust*.

Result: the app runs, signed by your personal team. The profile lasts seven days
for a free Apple ID. Re-run from Xcode, or re-sign in KagiStore, to extend it.

## Route C — Ad Hoc

Requires: paid membership, the device UDID registered in the team, an Ad Hoc
profile containing that device.

1. Register the UDID (KagiStore's Device Center shows the identifier it has
   stored; the developer portal accepts it directly).
2. Create an Ad Hoc provisioning profile for `app.kagistore.ios` that includes
   the device.
3. Archive in Xcode and choose *Distribute App → Ad Hoc*.
4. Install the exported `.ipa` with Apple Configurator, Xcode's devices window,
   or the OTA route below.

Result: an app signed for that specific device. The install survives restarts but
not profile expiry or revocation.

## Route D — OTA handoff

Requires: an already-signed `.ipa` (from route B or C), an HTTPS host, and a
manifest.

1. Build the manifest with the tested helper:

   ```sh
   python3 scripts/ota_manifest.py \
     --package-url "https://your-host.example/KagiStore.ipa" \
     --bundle-identifier app.kagistore.ios \
     --title KagiStore --version 1.0.0 --build 1 \
     -o manifest.plist
   ```

   The helper refuses a `software-package` URL that is not the IPA itself — a
   manifest pointing at the manifest installs nothing.
2. Upload both files to an HTTPS origin the device trusts.
3. Open, on the device:

   ```
   itms-services://?action=download-manifest&url=https%3A%2F%2Fyour-host.example%2Fmanifest.plist
   ```

4. Confirm in the prompt, then check the home screen. **Accepting the prompt is
   not an installation result**; iOS may still reject the signature or the
   profile.

## Recovery

| Symptom | Cause | Fix |
| --- | --- | --- |
| "Unable to Install" immediately | Signature or profile does not cover the bundle | Re-sign with a profile whose application identifier matches |
| App icon appears but launch fails | Profile not trusted on the device | Trust the developer in Settings → VPN & Device Management |
| App worked, then stopped after a few days | Profile expired | Re-install with a valid profile; KagiStore's Library shows remaining days |
| OTA prompt appears, nothing installs | Manifest or package mismatched, or the host certificate is not trusted | Rebuild the manifest with `scripts/ota_manifest.py`, verify the IPA digest |
| iOS refuses with a free-profile limit message | Too many apps signed by one free profile | Remove one of the apps iOS names in the message |

## Verifying what you installed

```sh
python3 scripts/release_checksums.py --check-metadata KagiStore.ipa 1.0.0
```

That compares your local file with the digest published in
`docs/website/data/releases.json`. If the version has no published digest, the
comparison is not possible and the release is not marked verified.
