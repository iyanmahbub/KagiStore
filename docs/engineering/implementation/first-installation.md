# First installation, without a computer

What KagiStore can and cannot do to get itself onto an iPhone, and the code behind each
statement.

## The finding

A website cannot install an app on a non-jailed iPhone. Safari hands an `.ipa` to the system
only when it is signed by a certificate iOS trusts for that device, and no public API lets a
web page or the app being installed sign anything. Two paths therefore exist for a **free**
Apple ID:

1. **A computer, once.** Xcode, or a desktop sideloading tool, signs with the account's
   development certificate.
2. **A signing app already on the phone.** The user downloads the package in Safari, opens it
   in an app that holds their Apple ID, and that app signs and installs it.

There is no third path. This is an Apple restriction, not an unimplemented feature: nothing
in this repository can remove it, and the site says so on the page rather than offering a
button that cannot work.

## The selected route: hand the package to an on-device signing app

Registered as `on-device-signer-handoff` in `docs/website/data/installation-methods.json`
(delivery channel `export`, no computer, no pairing, no paid membership) and rendered on the
install page under *Only an iPhone*.

Its one irreducible prerequisite: **a signing app must already be installed.** That app is
not KagiStore, is not named by the site, and is not maintained here. KagiStore's part begins
afterwards: the package it hands over must be real, and the site must not claim more than the
metadata proves.

## The missing link, now implemented

`releases.json` described releases, and `scripts/build_ipa.sh` produced an archive, but
nothing connected them: an artifact's checksum could only be typed by hand, which is a claim
rather than a measurement.

`scripts/publish_release.py` measures:

1. the archive is a zip containing exactly one `Payload/<Name>.app`;
2. its `Info.plist` matches this project's bundle identifier and the version and build being
   published;
3. the bundle is signed — `_CodeSignature/CodeResources` and `embedded.mobileprovision` both
   present — and an unsigned archive is refused;
4. `MinimumOSVersion` is not below the project's minimum, read from
   `data/compatibility.json` so the two cannot disagree;
5. the SHA-256 and byte size come from the file that was hashed;
6. the URL passes the same allow-list the release validator enforces, imported rather than
   copied.

Only then is an entry written with `status: "verified"` and an artifact carrying
`verified: true`. A failure writes nothing. `--dry-run` verifies and prints without touching
the file.

## What the website says, and refuses to say

- The install page states the prerequisite before the steps, and says plainly that with
  neither a signing app nor a computer there is no supported path.
- The release page renders only what the metadata contains. No artifact is published for the
  current version, so the page shows no download and no checksum, and the route text says so.
- The method is `available` in the registry because the handoff path exists and can be
  exercised; it is **not** device-verified, and `validation.device_verified` is `false`.

## What the four sources actually do, and what that changes

Read at the pins in `sources/source-register.md`. AltLoad's own README is the clearest
statement of the bootstrap problem, and it names three routes for **installing AltLoad
itself**:

1. **Direct install with a shared certificate**, accepted through a DNS configuration
   profile — the README says plainly that it "uses a shared certificate, so it can be
   revoked".
2. **AltStore or SideStore**, which the user must already run.
3. **The user's own signer**, given the published `AltLoad.ipa`.

It separately documents an `altpair` command that installs AltLoad from a computer. The
README also notes that on iOS 27 a system flow (Settings › Privacy & Security › Developer
Mode › Pair with AltLoad) replaces the pairing file that iOS 17.4–26 needs from a computer.

Three conclusions, kept apart because they are three different questions:

- **AltLoad's own first install** is not computerless for free accounts either: it is a
  shared certificate (which KagiStore does not have and could not obtain legitimately), an
  existing store, or a computer.
- **AltLoad installing other apps** works because AltLoad is already installed, is paired,
  and holds the user's certificate. That is the same position KagiStore is in *after* it is
  installed — which is why KagiStore's own signing and install work proceeds normally.
- **iOS 27's pairing flow removes the pairing-file prerequisite, not the signature
  prerequisite.** A free-account install still needs something on the device that holds the
  certificate.

KagiStore therefore offers the route it can actually honour (hand the package to a signing
app the user already has), states the shared-certificate route is not offered, and does not
pretend a website can sign.

## After installation

The app is not involved in its own first install. Once it launches, signing, provisioning and
installation of later packages happen inside KagiStore. A free account's profile lasts seven
days; the app's re-signing flow and the site's renewal note both say the same thing.

## Status

| Item | State |
| --- | --- |
| Registry entry + install page section | implemented, rendered by `docs/website/build.py` |
| Release publishing/measurement | implemented, 13 tests in `scripts/tests/test_publish_release.py`, executed |
| Website data validation | `scripts/check_site_data.py` passes with the new method (13 methods) |
| A published IPA artifact | **none** — no signed archive exists in this environment |
| End-to-end install on a device | **not performed**; needs a phone, a signer app and an archive |

## The routes, judged by the app

`KagiStoreKit/Sources/OnDevice/Installation/FirstInstallationEvaluator.swift` judges every
route in `data/installation-methods.json` against measured facts — iOS version, whether a
computer is to hand, the account, an existing signing app, an imported identity, a matching
profile, a pairing record, a transport — and returns either one installable route or a
refusal that names what is missing. The identifiers are the site's identifiers, and
`scripts/check_installation_routes.py` fails the gate if the two surfaces ever disagree.

The rule the evaluator encodes, and the gate now enforces on the data as well: **a first
installation always needs a computer or a signer already on the device.** A route claiming
otherwise fails with that sentence, because iOS installs only packages signed by an identity.

| Question | Answer on a free account |
| --- | --- |
| A. No signer, no computer | **Not possible.** `blocked`, naming the two ways out |
| B. Signer already installed | `on-device-signer-handoff`: hand a KagiStore package to it |
| C. Own Apple Account and identity | works, but the identity has to be created inside a signer; a free account's profile lasts seven days |
| D. Installing other IPAs afterwards | the signing routes (import, export, OTA, refresh) — all maintenance, all require KagiStore running |
| E. Self-update | re-hand the new package to the signer, or re-sign in KagiStore |

The app therefore offers no fake button. When the facts say "free account, no computer, no
signer", the screen shows the refusal above and the routes with their real prerequisites.

## The screen it feeds

The evaluator is not a library ornament. `KagiStore/Features/Installation/FirstInstallationSection.swift`
opens the Installation hub with its verdict, and `KagiStore/App/State/FirstInstallationStore.swift`
keeps that verdict current:

- **Measured facts** are read from what the app already holds — imported identities,
  stored profiles, saved pairing records, the account session, the running iOS version —
  and shown back as a short list so the user can see what the judgement rests on.
- **Undetectable facts** are questions, not assumptions. "Can you use a computer now?" and
  "Is a signing app already on this iPhone?" are two segmented pickers; an unanswered
  question makes the verdict `needsAnswers` rather than a refusal the facts do not support.
  The second is undetectable by design: other apps are sandboxed, and probing their schemes
  would need a declared allow-list plus a cooperating app, so KagiStore asks.
- **Every first-installation route** is listed with its prerequisites, its reason when
  unavailable (`Missing: …` / `Not known yet: …`) and the next action. Maintenance routes
  are omitted, because they run inside KagiStore and are not first installations.
- **Reassessment** happens when the stores that hold the facts change (`signing.$identities`,
  `$profiles`, `$accounts`, `pairing.$records`), when an answer changes, and on demand via
  *Recheck this device*.
- The section states that KagiStore will not use a shared certificate, so no blocked route
  invites the user to look for one.

Business judgement stays in `KagiStoreKit` — the section renders `RouteAssessment` and never
decides availability itself, which `scripts/check_installation_routes.py` now enforces: it
fails if the section calls the evaluator, if the store stops calling it, if
`AppEnvironment` stops holding it, if `KagiStoreApp` stops injecting it, if the installation
screen stops showing it, or if any route identifier is re-declared in the app layer.
