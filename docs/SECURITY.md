# Security

## Key material

Private keys, passwords, and tokens never leave the Keychain and are
never written to logs. Certificate import accepts `.p12`/DER/PEM
bytes, derives the identity, and stores the secret through the
Keychain service only; password fields are never echoed into state
dumps or diagnostics exports.

## Logging

`scripts/check_repo.py` fails the build when a `log.*` or `print`
call appears on the same line as a secret-shaped word (password,
passphrase, private key, API key, token, secret). Diagnostics and
backup exports redact the same vocabulary before writing.

## Packages are untrusted input

- Archive extraction refuses absolute, parent-relative, dot-prefixed,
  and backslashed entry paths (`ArchivePathGuard`), so a crafted
  package cannot escape its scratch directory.
- Preflight validation runs before any signing material is spent:
  payload structure, executables for the main app and every
  extension, and hostile paths.
- Profile authenticity (`ProfileCMSVerifier`) is separate from plist
  extraction, and the main app profile never authorizes an
  `.appex` it does not name.

## Dependencies

Apple system frameworks and reviewed package targets only. No
analytics or tracking code is included. The import allowlist in
`scripts/check_repo.py` enforces the dependency boundary on every Swift file.
