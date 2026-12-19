# How signing works

KagiStore signs packages entirely on device. There are two supported ways
to hold a signing identity, and one supported way to obtain the profile
that goes with it.

## The identity

**Imported certificate (fully local).** A `.p12` file plus its password
is imported in Certificates. The bytes are sealed into the keychain
(`CredentialVault`, generic password, device-only) and the parsed
`PKCS12Identity` — leaf certificate, private key, and the certificate
chain — stays in memory for the session. Nothing about this path leaves
the device.

**Account relay.** Optionally, Settings → Signing points at your own
relay endpoint and anisette server. Sign-in performs an HTTP exchange
with that relay (`RelayAccountAuthorizer`) and yields an `AccountSession`.
KagiStore itself contains no Apple authentication protocol code; the
relay is yours to operate. When no relay is configured, the certificate
path is the only path — and it is complete.

## The profile

Provisioning profiles are plain documents. Importing one parses it
(`ProvisioningProfile`) and stores the original bytes, which the signer
later embeds verbatim into the signed executable's embedded
provisioning slot. At install time `ProfileProvisioner.bestMatch` picks a
profile that covers the bundle identifier being signed — wildcard
profiles cover everything under their team.

## Engines and selection

Three engines implement the `SigningEngine` contract: **Core**
(`CoreSigningEngine`, the original pipeline), **Standard** (staged
resign flow, structural verification, no tweak injection), and
**Native** (full pipeline plus deep verification that re-parses every
signature and re-hashes code-directory pages). `AutomaticSelection`
walks Core → Standard → Native against the request's required
capabilities and fails closed (`StoreError.noCompatibleEngine`) when
nothing qualifies; `SigningConfiguration` chooses the selection policy
and whether an explicitly chosen engine may fall back.

## What the signer does

`CoreSigningEngine` operates on the extracted `.app` tree:

1. **Locate binaries.** The main executable plus every `.appex`
   executable get entitlements; frameworks and support binaries are
   identity-signed only.
2. **Build entitlements.** `EntitlementsPolicy.resolve` starts from the
   profile's granted entitlements, normalizes
   `application-identifier` to the exact bundle being signed, drops
   profile-carried keys the bundle must not carry, and applies request
   overrides (for example the memory-limit flag).
3. **Hash.** Page hashes cover `[0, codeLimit)` at 4 KiB pages with
   SHA-256. Special slots carry Info.plist (1), the requirements blob
   (2), and entitlements (5). The requirements blob is the canonical
   single-identifier requirement for the bundle being signed.
4. **Serialize the code directory** (version `0x20400`, SHA-256) with the
   team identifier and executable segment range filled in for the main
   binary.
5. **Sign the code directory** into a detached CMS `SignedData`
   (`CMSSigner`): signed attributes are content-type plus message-digest,
   re-encoded as a DER SET for signing and as `[0]` inside the
   SignerInfo, digest and signature algorithms are SHA-256 with
   ECDSA-P256 or RSA as the key dictates, and the certificate chain comes
   from the PKCS#12.
6. **Fixed point.** The signature length affects the `LC_CODE_SIGNATURE`
   slot, which affects the hashed content, which affects the signature.
   The signer iterates from an initial 1024-byte guess until the embedded
   blob size equals the built size (at most eight passes), writing from
   pristine image data every time.
7. **Repack.** Modified binaries are written back into a fresh ZIP with
   the archive layer (`ZipArchiveWriter`), and the result is re-inspected
   to confirm the bundle identifier survived.

FAT (universal) binaries are rejected with a clear error — packages
installed on a single device are always thin.

## Verification

`KagiStoreKit/Tests/KagiStoreKitTests/SigningTests.swift` covers the
DER codec round trip, profile parsing (exact and wildcard coverage,
expiry), entitlement resolution and its failure modes, Mach-O slot
preparation and attach, and the code-directory binary layout down to
special-slot positions.
