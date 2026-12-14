# Security and Privacy

KagiStore handles Apple account credentials, signing identities, pairing records, provisioning profiles, and local device-transfer data. These values must stay in protected local storage where possible, must not appear in logs or diagnostics, and must only be shared with explicit user consent. The app has no analytics or advertising SDKs; network requests support user-invoked product features and configured release or service endpoints.

## Reporting a vulnerability

Please report security issues privately through GitHub's **Report a vulnerability** option on the repository Security tab when it is available. If private reporting is not enabled, contact the maintainers through a trusted private channel and avoid posting exploit details publicly until a fix is coordinated. Include the affected version, reproduction steps, impact, and any relevant logs after removing account identifiers, tokens, certificates, and device data. Do not attach private keys, provisioning profiles, pairing files, or production credentials.

## Security expectations

- Keep signing identities and service credentials out of source control, fixtures, issue reports, and CI logs.
- Treat local HTTP transfer services as trusted-network-only; Basic Authentication does not encrypt traffic.
- Verify release checksums and use only the project's published release channels.
- Review dependency and endpoint changes before release, and preserve the notices required by the repository's licenses.
