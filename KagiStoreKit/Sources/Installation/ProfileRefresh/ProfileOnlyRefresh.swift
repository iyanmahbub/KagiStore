//
//  ProfileOnlyRefresh.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Renewing a provisioning profile without re-signing the package.
///
/// A profile is what expires first on a sideloaded build: the certificate and
/// the app are still fine, but the profile that authorises it is not. When that
/// is the *only* thing that changed, asking the device's `misagent` service for
/// a fresh profile is enough — re-signing the whole IPA would produce a new
/// signature and a new install for nothing.
///
/// The interesting part is knowing when it is *not* enough, and this type says
/// so instead of pretending: a changed version, a revoked or expired identity,
/// or a session that never negotiated `renewProvisioningProfile` all fall back
/// to a full re-sign or a refusal.
public struct ProfileOnlyRefreshPlan: Sendable, Equatable {
    /// What the caller knows before deciding.
    public struct Evidence: Sendable, Equatable {
        /// Whether the app is installed on the device at all.
        public let isInstalled: Bool
        /// The profile currently installed, when its expiry could be read.
        public let installedProfileExpiry: Date?
        /// The identity the installed build was signed with, when it is known.
        public let identity: SigningIdentityCandidate?
        /// Whether that identity is currently revoked, per a verified answer.
        public let identityIsRevoked: Bool
        /// The version installed on the device, when a listing established it.
        public let installedVersion: String?
        /// The version the Library would install now.
        public let libraryVersion: String?
        /// What the authenticated session negotiated.
        public let capabilities: DeviceLinkCapabilities
        /// The link's own state, so a disconnected device is not asked.
        public let linkState: DeviceLinkState

        public init(
            isInstalled: Bool,
            installedProfileExpiry: Date?,
            identity: SigningIdentityCandidate?,
            identityIsRevoked: Bool = false,
            installedVersion: String? = nil,
            libraryVersion: String? = nil,
            capabilities: DeviceLinkCapabilities = [],
            linkState: DeviceLinkState = .disconnected
        ) {
            self.isInstalled = isInstalled
            self.installedProfileExpiry = installedProfileExpiry
            self.identity = identity
            self.identityIsRevoked = identityIsRevoked
            self.installedVersion = installedVersion
            self.libraryVersion = libraryVersion
            self.capabilities = capabilities
            self.linkState = linkState
        }
    }

    /// Why a profile-only renewal is the right shape of work.
    public enum Reason: String, Sendable, Equatable, CaseIterable {
        /// The installed profile is close to expiring.
        case profileNearingExpiry
        /// The installed profile has already expired.
        case profileExpired
        /// The installed profile's expiry could not be read; asking is honest.
        case profileExpiryUnknown

        public var title: String {
            switch self {
            case .profileNearingExpiry: return "The profile is close to expiring"
            case .profileExpired: return "The profile expired"
            case .profileExpiryUnknown: return "The installed profile expiry could not be read"
            }
        }
    }

    /// Why the cheap path is not available.
    public enum Blocker: Sendable, Equatable {
        /// Nothing is installed on the device, so there is no profile to renew.
        case notInstalled
        /// The device session is not authenticated.
        case sessionNotAuthenticated
        /// The session never negotiated profile renewal.
        case capabilityNotNegotiated
        /// The certificate behind the build is revoked.
        case identityRevoked
        /// The identity expired, so a new profile alone would not help.
        case identityExpired(notAfter: Date)
        /// No identity is known for the installed build.
        case identityUnknown
        /// The Library would install a different version: that is an update, not a renewal.
        case versionChanged(installed: String, available: String)
        /// The installed profile is healthy; there is no work to invent.
        case profileHealthy(until: Date)

        public var title: String {
            switch self {
            case .notInstalled:
                return "The app is not installed on this device"
            case .sessionNotAuthenticated:
                return "The device session is not authenticated"
            case .capabilityNotNegotiated:
                return "The session did not negotiate profile renewal"
            case .identityRevoked:
                return "The signing certificate is revoked"
            case .identityExpired:
                return "The signing certificate expired"
            case .identityUnknown:
                return "The certificate behind the installed build is not known"
            case .versionChanged:
                return "The available build is a different version"
            case .profileHealthy(let until):
                let when = until.formatted(date: .abbreviated, time: .omitted)
                return "The installed profile is valid until \(when)"
            }
        }

        public var recovery: String {
            switch self {
            case .notInstalled:
                return "Install the app first; there is nothing to renew."
            case .sessionNotAuthenticated:
                return "Connect the device and sign in again, then retry the renewal."
            case .capabilityNotNegotiated:
                return "Re-sign and reinstall the package, or update the device session."
            case .identityRevoked, .identityExpired, .identityUnknown:
                return "Re-sign the app with a healthy certificate; a profile alone cannot fix this."
            case .versionChanged:
                return "Run the normal update instead of a renewal."
            case .profileHealthy:
                return "Nothing to do until the profile is closer to expiry."
            }
        }
    }

    /// The decision.
    public enum Decision: Sendable, Equatable {
        /// Ask `misagent` for a fresh profile and leave the signed app in place.
        case renewProfileOnly(Reason)
        /// Renew nothing locally: the package has to be signed again.
        case fullResign(Blocker)
        /// Do nothing and explain.
        case refuse(Blocker)

        public var isProfileOnly: Bool {
            if case .renewProfileOnly = self { return true }
            return false
        }

        public var blocker: Blocker? {
            switch self {
            case .renewProfileOnly: return nil
            case .fullResign(let blocker), .refuse(let blocker): return blocker
            }
        }
    }

    /// Decides between a profile-only renewal, a full re-sign and a refusal.
    ///
    /// An app whose profile is still inside the renewal window needs nothing,
    /// and is reported as a refusal with the honest reason rather than as work.
    public static func decide(
        _ evidence: Evidence,
        now: Date = Date(),
        renewalWindow: TimeInterval = 24 * 60 * 60
    ) -> Decision {
        guard case .ready = evidence.linkState else {
            return .refuse(.sessionNotAuthenticated)
        }
        guard evidence.capabilities.contains(.renewProvisioningProfile) else {
            return .refuse(.capabilityNotNegotiated)
        }
        guard evidence.isInstalled else {
            return .refuse(.notInstalled)
        }
        if let installed = evidence.installedVersion,
            let available = evidence.libraryVersion,
            installed != available
        {
            return .fullResign(.versionChanged(installed: installed, available: available))
        }
        guard let identity = evidence.identity else {
            return .fullResign(.identityUnknown)
        }
        if evidence.identityIsRevoked {
            return .fullResign(.identityRevoked)
        }
        if let notAfter = identity.notAfter, notAfter <= now {
            return .fullResign(.identityExpired(notAfter: notAfter))
        }
        guard let expiry = evidence.installedProfileExpiry else {
            // Installed, but the expiry could not be read: ask the device.
            return .renewProfileOnly(.profileExpiryUnknown)
        }
        let remaining = expiry.timeIntervalSince(now)
        if remaining <= 0 {
            return .renewProfileOnly(.profileExpired)
        }
        if remaining <= renewalWindow {
            return .renewProfileOnly(.profileNearingExpiry)
        }
        // Nothing to do: the profile is healthy, so there is no work to invent.
        return .refuse(.profileHealthy(until: expiry))
    }
}

/// Performs the profile-only renewal over whichever link is injected.
///
/// It never reports a renewal it did not perform: an unavailable transport, a
/// refused request or a missing capability each come back as their own typed
/// answer, and the caller decides what to show.
public actor ProfileOnlyRefreshService {
    private let link: any DeviceLink

    public init(link: any DeviceLink) {
        self.link = link
    }

    /// What one renewal attempt produced.
    public enum Outcome: Sendable, Equatable {
        /// The device accepted a fresh profile, valid until the returned date.
        case renewed(until: Date)
        /// The cheap path is not the right one; the caller re-signs instead.
        case requiresFullSign(ProfileOnlyRefreshPlan.Blocker)
        /// No work was attempted, with the reason.
        case refused(ProfileOnlyRefreshPlan.Blocker)
        /// The device was asked and the request failed. Nothing was renewed.
        case failed(reason: Failure, detail: String)

        /// Why a renewal request did not complete. Typed, never an empty success.
        public enum Failure: String, Sendable, Equatable {
            case noSupportedTransport
            case pairingRequired
            case staleSession
            case unauthenticated
            case deviceRejected
            case timedOut
            case cancelled
            case unknown

            public var title: String {
                switch self {
                case .noSupportedTransport: return "No authenticated device transport"
                case .pairingRequired: return "A pairing record is needed"
                case .staleSession: return "The saved credential is no longer accepted"
                case .unauthenticated: return "The session is not authenticated"
                case .deviceRejected: return "The device refused the request"
                case .timedOut: return "The device did not answer in time"
                case .cancelled: return "The renewal was cancelled"
                case .unknown: return "The renewal failed"
                }
            }
        }

        public var renewedUntil: Date? {
            if case .renewed(let until) = self { return until }
            return nil
        }
    }

    /// Renews the profile for one installed bundle.
    public func refresh(
        bundleIdentifier: String,
        evidence: ProfileOnlyRefreshPlan.Evidence,
        now: Date = Date()
    ) async -> Outcome {
        let identifier = bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !identifier.isEmpty else {
            return .requiresFullSign(.identityUnknown)
        }
        let decision = ProfileOnlyRefreshPlan.decide(evidence, now: now)
        switch decision {
        case .refuse(let blocker):
            return .refused(blocker)
        case .fullResign(let blocker):
            return .requiresFullSign(blocker)
        case .renewProfileOnly:
            break
        }

        // Re-check the live session rather than trusting the snapshot that was
        // handed in: the link may have dropped between the plan and the call.
        let state = await link.state
        guard case .ready = state else {
            return .refused(.sessionNotAuthenticated)
        }
        let capabilities = await link.capabilities
        guard capabilities.contains(.renewProvisioningProfile) else {
            return .refused(.capabilityNotNegotiated)
        }
        do {
            let until = try await link.renewProfile(bundleIdentifier: identifier)
            return .renewed(until: until)
        } catch let error as DeviceLinkError {
            switch error {
            case .unauthenticated:
                return .refused(.sessionNotAuthenticated)
            case .unsupportedCapability:
                return .refused(.capabilityNotNegotiated)
            case .transportUnavailable:
                return .failed(
                    reason: .noSupportedTransport,
                    detail: "This build has no authenticated device transport, so the profile "
                        + "was not renewed. The installed build was left untouched.")
            case .pairingRequired:
                return .failed(
                    reason: .pairingRequired,
                    detail: "No pairing record can open a session with this device.")
            case .stalePairing:
                return .failed(
                    reason: .staleSession,
                    detail: "The saved credential is no longer accepted by the device.")
            case .deviceRejected(let reason):
                return .failed(reason: .deviceRejected, detail: reason)
            case .timedOut:
                return .failed(
                    reason: .timedOut, detail: "The device did not answer before the deadline.")
            case .cancelled:
                return .failed(reason: .cancelled, detail: "The renewal was cancelled.")
            }
        } catch {
            return .failed(
                reason: .unknown,
                detail: "The device answered with an error that was not a device-link error.")
        }
    }
}
