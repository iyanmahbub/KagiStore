//
//  LiveInstallProviderSet.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//

import Foundation

/// A point-in-time snapshot of the capabilities that are actually available
/// to an installation flow. Callers build this from live account, signer and
/// device-link state rather than relying on a product-wide optimistic default.
public struct LiveInstallProviderSnapshot: Sendable {
    public let hasInstaller: Bool
    public let hasPairingRecord: Bool
    public let deviceState: DeviceLinkState
    public let deviceCapabilities: DeviceLinkCapabilities
    public let hasAuthenticatedAppleAccount: Bool
    public let hasUsableSigningIdentity: Bool
    public let supportsLocalHandoff: Bool

    public init(
        hasInstaller: Bool,
        hasPairingRecord: Bool,
        deviceState: DeviceLinkState,
        deviceCapabilities: DeviceLinkCapabilities,
        hasAuthenticatedAppleAccount: Bool,
        hasUsableSigningIdentity: Bool,
        supportsLocalHandoff: Bool
    ) {
        self.hasInstaller = hasInstaller
        self.hasPairingRecord = hasPairingRecord
        self.deviceState = deviceState
        self.deviceCapabilities = deviceCapabilities
        self.hasAuthenticatedAppleAccount = hasAuthenticatedAppleAccount
        self.hasUsableSigningIdentity = hasUsableSigningIdentity
        self.supportsLocalHandoff = supportsLocalHandoff
    }

    /// True only after the concrete transport has authenticated its peer.
    public var hasAuthenticatedInstallTransport: Bool {
        guard deviceState.isReady else { return false }
        return deviceCapabilities.contains(.installPackage)
    }
}

extension InstallProviderSet {
    /// Constructs providers from live subsystem evidence.
    ///
    /// A saved pairing record is not treated as an open session. Likewise,
    /// account presence is not treated as a signing identity, and an OTA
    /// handoff is not treated as direct device installation.
    public static func live(_ snapshot: LiveInstallProviderSnapshot) -> InstallProviderSet {
        let paired = snapshot.hasPairingRecord
        let directInstall = snapshot.hasAuthenticatedInstallTransport
        let canHandoff = snapshot.supportsLocalHandoff

        var providers: [any InstallProvider] = [
            DeclaredInstallProvider(
                stage: .bootstrap,
                availability: snapshot.hasInstaller ? .onDevice : .unavailable,
                detail: snapshot.hasInstaller
                    ? "The KagiStore installer is available on this device."
                    : "The installer is not available in this environment."),
            DeclaredInstallProvider(
                stage: .pairing,
                availability: paired ? .onDevice : .unavailable,
                detail: paired
                    ? "A pairing record is stored; an authenticated session is still required."
                    : "No pairing record is available."),
            DeclaredInstallProvider(
                stage: .transport,
                availability: directInstall ? .onDevice : .unavailable,
                detail: directInstall
                    ? "An authenticated device session negotiated package installation."
                    : "No authenticated device-install transport is available."),
            DeclaredInstallProvider(
                stage: .authentication,
                availability: snapshot.hasAuthenticatedAppleAccount ? .onDevice : .unavailable,
                detail: snapshot.hasAuthenticatedAppleAccount
                    ? "An authenticated Apple Account session is available."
                    : "Sign in to an Apple Account before requesting Apple-backed signing."),
            DeclaredInstallProvider(
                stage: .signing,
                availability: snapshot.hasUsableSigningIdentity ? .onDevice : .unavailable,
                detail: snapshot.hasUsableSigningIdentity
                    ? "A usable signing identity is available."
                    : "No usable signing identity is available."),
            DeclaredInstallProvider(
                stage: .installation,
                availability: directInstall || canHandoff ? .onDevice : .unavailable,
                detail: directInstall
                    ? "The authenticated device session can install packages."
                    : (canHandoff
                        ? "A local handoff is available; iOS must complete the installation."
                        : "Neither direct installation nor a local handoff is available."),
            ),
            DeclaredInstallProvider(
                stage: .verification,
                availability: directInstall ? .onDevice : (canHandoff ? .onDevice : .unavailable),
                detail: directInstall
                    ? "The linked device can be queried after installation."
                    : (canHandoff
                        ? "The handoff can be verified as delivered, but device installation is not confirmed."
                        : "No installation-result verification path is available."),
            ),
            DeclaredInstallProvider(
                stage: .recovery,
                availability: .onDevice,
                detail: "KagiStore can record the failure and present recovery guidance."),
        ]

        // Do not let a stale pairing record imply a transport. The provider
        // set intentionally keeps pairing and transport as separate stages.
        if !paired, !directInstall {
            providers.removeAll { $0.stage == .pairing }
            providers.append(
                DeclaredInstallProvider(
                    stage: .pairing,
                    availability: .unavailable,
                    detail: "Pairing has not been completed.")
            )
        }

        return InstallProviderSet(providers: providers)
    }
}
