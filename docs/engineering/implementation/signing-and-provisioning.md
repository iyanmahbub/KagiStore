# Signing and provisioning

How the signing department decides whether it may sign, in the order it decides.

## The gate, in order

`SigningEligibility.validate` runs before any byte is written, for every engine
(`NativeSigner`, `StandardSigner`) and therefore for Core as well. It refuses on the first
problem it cannot continue past, and the two new gates refuse with **every** reason a
certificate or profile is unusable rather than the first one found.

1. **Targets.** The main and nested bundle identifiers are valid and unique; profile
   assignments match the retained targets.
2. **Profile currency.** `ProvisioningProfile.isValid()` — expiry, future dating, and CMS
   signature verification.
3. **Certificate** (`CertificateProvider`). Private key present and of a supported type,
   key proved to match the certificate, validity window covers now, team named, chain
   present, and the certificate's named purpose is not something else (passes, push,
   website notifications, installer packages).
4. **Revocation.** A fresh, verified OCSP good response for this exact certificate.
5. **Team, coverage, device** (`SigningEligibility.validateTeam`).
6. **Entitlements** (`EntitlementsPolicy.resolve`) — requested entitlements must be
   authorized by the profile; nothing is silently granted.
7. **Profile contents** (`ProfileValidator`) — signature, expiry, bundle coverage, team,
   application-identifier prefix, certificate listed by exact DER, device membership, and
   the profile's kind.
8. **Nested bundles.** Each extension is validated independently against its own profile;
   the main profile never authorizes an extension.

## Certificate lifecycle

- Import produces a `PKCS12Identity`; the private key is proved against the certificate and
  `certificateKeyMatchVerified` records that fact. It is never assumed.
- `signingKeyStatus` distinguishes an available key from unavailable or unsupported.
- `SigningIdentityAvailability` answers the cheaper question ("is this identity usable right
  now?") for badges and queue admission, from consent, revocation and expiry.
- `CertificateProfileLifecycle` forecasts expiry and describes the relationship between a
  certificate and a profile; `CertificateProvider` is the authority for a specific signing
  attempt.
- A certificate is authorized by a profile only by exact DER equality. Same team, same name
  and same expiry are not authorization.

## Provisioning profile kinds

Derived from the profile's own contents, never from its name:

| Contents | Kind | Installs on a device |
| --- | --- | --- |
| Device list, `get-task-allow` true | Development | yes |
| Device list, `get-task-allow` false | Ad Hoc | yes |
| No device list, `ProvisionsAllDevices` | Enterprise | yes |
| No device list, not universal | App Store | **no** |
| Device list, `get-task-allow` unreadable | Unrecognized | not claimed |

The distinction is load-bearing: an App Store profile signs for submission and cannot
install on a device. Signing still accepts it for export and OTA handoff, where it is a
legitimate choice; any install path must pass `requiredForInstall: true`, which turns that
into a refusal.

## Entitlement compatibility

`EntitlementsPolicy` remains the only place that decides which requested entitlements a
profile may grant, and it throws rather than degrading a request. The validator does not
duplicate it: it checks profile-level facts (prefix, team, device, certificate, kind), and
`SigningEligibility` calls both.

## Diagnostics

A refusal names every blocking finding, joined into one sentence, and the validator reports
the profile's kind alongside. That replaces "the profile is unavailable" with what is
actually wrong: an expired profile, an unauthorized certificate and a bundle the profile
does not cover are three different sentences, and a user with two problems was previously
told about one.

## What is not signed on trust

No engine skips these gates, and there is no fallback that proceeds after a failed
validation. A failure leaves the imported package untouched: validation reads, it does not
rewrite.
