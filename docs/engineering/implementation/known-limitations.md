# Known limitations

Each entry states the technical reason, what would clear it, and what remains independent.

## 0. A first install needs a signing app or a computer

**Reason.** iOS installs a package only when a certificate iOS trusts signed it. No public
API lets a web page, or an app that is not yet installed, sign anything. With a free Apple ID
the two paths are a one-time computer or an on-device signing app the user already has.

**What would clear it.** Nothing available to this project: an authorised distribution
mechanism that does not require a signature, which Apple does not offer.

**Implemented anyway.** The package publishing pipeline measures and records what it
published, the site states the prerequisite before the steps, and the registry reports the
route honestly — including that no artifact is published yet.

## 0b. The release automation has never run on GitHub

**Reason.** The measurement, the recording, the refusals, the rollback and the site rebuild
are executed by tests here; the workflow itself needs a GitHub runner and a signed asset,
neither of which exists in this environment.

**What would clear it.** The publish workflow on the default branch (`dev`), a token that can
read and dispatch Actions, and one signed package — then reading the run and the deployed
page. `check_release_automation.py --remote` reports the first two as measured facts, not
assumptions.

## 1. No authenticated device transport

**Reason.** Both device transports need primitives that are not available to third-party
iOS apps: the classic lockdown session needs pair-verify's RSA host signature and a
TLS-PSK channel, and RemotePairing needs TLS-PSK cipher suites that iOS does not expose to
apps. Neither is reachable through public API.

**What would clear it.** A documented, permitted mechanism for a third-party app to open
either session on a non-jailbroken device — or a device-capture-backed specification for a
channel that iOS does permit.

**Still independent.** Pairing record parsing and validation, key-set auditing, registry
and reconciliation, control-channel framing, session authorisation, deadline and
cancellation handling, and response validation are all implemented and tested as far as
scripts can test them.

## 2. Pair-verify is not implemented

**Reason.** Implementing it requires the exact message layout and key derivation, which
public references describe only partially and the pinned sources express through a
third-party crate. Writing a handshake from a partial recollection would be inventing
protocol fields, which this repository does not do.

**What would clear it.** A public specification of the message bodies, or the crate's own
documentation of them, plus a decision on RSA signing without CryptoKit support.

**Still independent.** HKDF/ChaCha20 components could be built and tested in isolation;
they are not built yet because there is nothing to plug them into.

## 3. RSD and the installation services are absent

**Reason.** Each needs an authenticated transport (1) and a service protocol whose
messages are not publicly specified.

**Still independent.** `DeviceServiceChannel` already models typed requests and responses
and validates them; the clients sit behind that protocol and can be written the moment a
transport exists.

## 4. JIT and LiveContainer

**Reason.** JIT requires a debugger-style attach that iOS grants only through specific
entitlements and provisioning; LiveContainer requires its container app installed and
launched. Neither is implementable in this environment, and claiming either would be
fabrication.

## 5. A profile without an `application-identifier` is now refused

**Reason.** The validator treats a missing `application-identifier` as blocking, because a
profile that cannot state its own application identifier cannot be checked against the
bundle it claims to authorize. Entitlement resolution would fail later anyway; refusing
earlier means the reason is named.

**Risk.** A hand-edited or unusually shaped profile that previously reached signing will now
be refused. That is the intended direction — fail closed — and it is recorded here rather
than discovered by a user.

## 6. Download and install state share one store

**Reason.** `DownloadStore` predates the installation department split. Separating it is
a refactor that cannot be verified without a compiler, so it is documented rather than
attempted.

## 7. 22 of 26 source repositories are not pinned

**Reason.** Canonical URLs were not resolved and verified here. See
`sources/source-register.md` for what clearing it requires. No feature decision rests on an
unpinned repository.

## 8. Apple Account flows are unverified

**Reason.** They require network access to Apple, an account, and Anisette data. Code and
typed errors exist; no end-to-end run has happened in this environment.
