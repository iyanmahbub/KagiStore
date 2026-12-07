# Security and Privacy

KagiStore keeps sensitive credentials in the device Keychain and relies on the operating system's protected storage rather than writing secrets into application preferences or logs. Package, certificate, and signing operations should use local secure storage and explicit user consent.

The application has a zero-telemetry architecture: it does not include analytics or advertising SDKs and does not transmit usage events. Network access is limited to user-initiated product operations and configured service endpoints. Review third-party dependencies and endpoint configuration before release.
