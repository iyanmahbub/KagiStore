# Installation and distribution

How KagiStore reaches a real iPhone, what each route proves, and what has to be
true before a package is offered as installable.

The public-facing version of this material lives on the website
(`docs/website/install.html`, `docs/website/download.html`). These documents are
the maintainer-facing record: they include the commands, the secrets, and the
checks the website only summarises.

| Document | What it covers |
| --- | --- |
| [first-install.md](first-install.md) | The four ways to get the app onto a device, with prerequisites and recovery. |
| [release-workflow.md](release-workflow.md) | What the release workflow does, the secrets it needs, and how a release earns `verified`. |
| [distribution-eligibility.md](distribution-eligibility.md) | Which channels are available where, including why EU alternative distribution does not apply here. |
| [installation-lifecycle.md](installation-lifecycle.md) | The per-operation states, how real failures map onto named obstacles, recovery and its limits, and what the journal keeps. |
| [device-presence.md](device-presence.md) | Why an unavailable listing is not an empty one, how presence becomes Present/Absent/Unknown, and how one listing serves the Library and the queue. |

## The short version

1. **You need a signing identity.** iOS installs only packages signed with a
   certificate the device trusts and a provisioning profile that covers the
   bundle identifier and, for Ad Hoc or development, the device.
2. **Pick a route that matches your account.**

   | You have | Use | Expires |
   | --- | --- | --- |
   | A Mac and a paid membership | TestFlight | 90 days per build, then re-upload |
   | A Mac and any Apple ID | Xcode run to your device | 7 days (free) or 1 year (paid) |
   | A Mac and a paid membership, device UDID registered | Ad Hoc export | When the profile expires |
   | An already-signed IPA | OTA handoff over HTTPS | When the profile expires |

3. **Nothing here can bypass step 1.** KagiStore signs with your identity; it
   does not have, and does not ask for, a way around Apple's signature check.

## What is not available

* **Direct device installation from the phone** needs an authenticated device
  session. No such transport ships, so the app reports that channel as
  unavailable rather than pretending a stored pairing record is a session.
* **EU alternative distribution** (alternative marketplaces, web distribution
  under the DMA) applies to distribution in the EU and is not available in
  Bangladesh or elsewhere.

## What the repository proves by itself

The build and distribution machinery here is verified as far as it can be without
Apple credentials:

* `scripts/check_release_metadata.py` refuses release metadata that claims a
  verified artifact without a URL, a full SHA-256 and `verified: true`, or that
  points outside the project's own release hosts.
* `scripts/release_checksums.py` computes and verifies artifact digests, and can
  check a local file against the digest published for a version.
* `scripts/ota_manifest.py` builds the OTA manifest and refuses one whose
  `software-package` asset is not the IPA.
* `scripts/check_website.py` proves the published pages match the builder, that
  every page carries the shared shell and navigation, and that the metadata is
  publishable.

What it cannot prove is that a particular build installed and launched on a
particular device. That requires a device and a signing identity.
