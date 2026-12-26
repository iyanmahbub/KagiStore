# Security boundaries

## Secrets

- Pairing payloads, certificates, profiles and Apple credentials live in the device-only
  Keychain through `CredentialVault`. The workspace JSON file is not a secret store; the
  legacy `pairing.json` is migrated once and removed only after a successful write.
- Exporting a pairing record is an explicit user action that re-serialises the stored
  payload; nothing exports silently.
- No secret is ever written to logs. `StoreLog` entries are diagnostics, not payloads.

## Trust boundaries

1. **File → record.** An imported file is untrusted. Size, type, required fields and now
   key-set shape are checked; a record that cannot support a session is flagged, not
   silently accepted as equal to a good one.
2. **Record → authorisation.** Possession of a record is not authorisation. A session value
   can only be produced when a transport reports a verified identity that matches the
   registry entry, a credential is held, the audit passed, and a capability was negotiated.
3. **Authority → capability.** Capabilities are recorded from demonstrated operations only.
   There is no code path that sets `installs` from a transport type, a pairing file, or a
   URL being accepted.
4. **Device → device.** Every attempt is recorded against one identifier; a failed attempt
   writes a timestamp and nothing else.

## Anti-patterns this repository refuses

- Substituting ordinary TLS for TLS-PSK and calling it a session.
- Fabricating pair-verify messages, tunnel frames, RSD service lists, or install results.
- Treating a scripted transport in a test as evidence about a device.
- Weakening signature or provisioning checks to make a workflow "work".
