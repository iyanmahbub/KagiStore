# Distribution eligibility

Which routes KagiStore can be distributed through, and where. This is written to
be conservative: if a claim is not certain, it is stated as a requirement rather
than a promise.

## Routes and their requirements

| Route | Account | Device registration | Hosting | Notes |
| --- | --- | --- | --- | --- |
| Development build (Xcode) | Free or paid Apple ID | Automatic, per device | None | 7-day profile on a free account |
| TestFlight | Paid membership | None | Apple hosts the build | 90 days per build, internal testers immediate |
| Ad Hoc | Paid membership | Each device UDID must be in the team | Any HTTPS host for OTA | Profile limits how many devices it covers |
| Enterprise (in-house) | Apple Developer Enterprise Program | Organisation members | Any HTTPS host | Requires an organisation and Apple approval; not applicable to this project |
| App Store | Paid membership | None | Apple | Review required; an app that sideloads other apps is not eligible |

## Bangladesh

* The App Store, TestFlight and Ad Hoc distribution are available in Bangladesh
  with a paid Apple Developer Program membership.
* **EU alternative distribution does not apply.** Alternative marketplaces and
  web distribution exist because of the EU Digital Markets Act; they are not
  available for distribution in Bangladesh, and KagiStore does not claim
  otherwise.
* Enterprise distribution requires an organisation enrolled in the Apple
  Developer Enterprise Program; it is not a route for this project.
* A free Apple ID can sign a development build on a device the account owns, with
  seven-day profiles and the free-profile app limit iOS enforces.

Nothing above changes what iOS will accept: a package whose signature or profile
does not check out is refused by the device regardless of the route that
delivered it.

## What this means for a first install

The realistic paths for the project owner in Bangladesh are, in order:

1. **TestFlight**, if a paid membership is available — no UDID handling, Apple
   serves the build, and the same build works on any device the owner invites.
2. **Xcode development build** on the owner's Mac, free Apple ID — works today
   with no membership, expires weekly.
3. **Ad Hoc + OTA**, once the device UDID is registered and a paid membership
   exists.

The repository cannot perform any of these steps for the owner: each one needs an
Apple account and, for the first two, a Mac with Xcode. What it can do — and does
— is build the package, generate the manifest, record the digest, and refuse to
call any of it verified until someone confirms the install on a device.
