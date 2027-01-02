//
//  ProfileProvisioner.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Obtains provisioning profiles for the apps KagiStore signs.
///
/// Profile provisioning is the counterpart of certificate issuance: given a
/// session and an App ID request, the portal returns a profile document.
/// KagiStore also supports importing profiles the user already has, which
/// is the common path for certificate-only setups.
public enum ProfileProvisioner {
    public enum ProvisionError: Error, Equatable {
        case notConfigured
        case portalFailed(String)
        case badResponse
        case portalContractUnavailable
    }

    /// A request for a profile covering one bundle identifier.
    public struct ProfileRequest: Sendable, Equatable {
        public let bundleIdentifier: String
        public let displayName: String
        /// Explicit devices for development profiles; empty means the
        /// portal's default set.
        public let deviceUDIDs: [String]
        /// Use a wildcard App ID (`TEAM.*`) when the account has quota.
        public let wildcard: Bool

        public init(
            bundleIdentifier: String, displayName: String,
            deviceUDIDs: [String] = [], wildcard: Bool = false
        ) {
            self.bundleIdentifier = bundleIdentifier
            self.displayName = displayName
            self.deviceUDIDs = deviceUDIDs
            self.wildcard = wildcard
        }
    }

    /// Fails closed until an authenticated Apple Developer Portal contract
    /// is implemented. Relay `AccountSession` tokens are not Apple portal
    /// credentials and are never transmitted. User-selected profiles remain
    /// importable through `import(contentsOf:)`.
    @available(
        *, deprecated, message: "Apple Developer Portal provisioning is unavailable until its authenticated contract is implemented."
    )
    public static func request(
        _ request: ProfileRequest,
        session: AccountSession,
        portalURL: URL,
        http: HTTPClient = URLSessionHTTPClient()
    ) async throws -> ProvisioningProfile {
        _ = request
        _ = session
        _ = portalURL
        _ = http
        throw ProvisionError.portalContractUnavailable
    }

    /// Requests a development profile through the authenticated native Apple
    /// Developer Portal session. This is deliberately separate from the legacy
    /// relay-account overload below: relay credentials are never sent to Apple.
    /// The downloaded CMS document is parsed and checked against the requested
    /// team and bundle identifier before it is returned to the caller.
    public static func request(
        _ request: ProfileRequest,
        session: AppleIDNativeSession,
        anisette: AnisetteHeaderBundle,
        teamIdentifier: String,
        portal: AppleDeveloperPortalClient = AppleDeveloperPortalClient()
    ) async throws -> ProvisioningProfile {
        let bundleIdentifier = request.bundleIdentifier
            .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard BundleIdentifierPolicy.isValid(bundleIdentifier),
            !request.wildcard,
            request.deviceUDIDs.isEmpty
        else {
            throw ProvisionError.badResponse
        }
        let team = try AppleDeveloperTeamIdentifier(teamIdentifier).rawValue
        // Preserve the portal's typed failures so the caller can apply the
        // one-retry Anisette refresh and session-expiry policy centrally.
        let data = try await portal.developmentProfile(
            bundleIdentifier: bundleIdentifier,
            appName: request.displayName,
            session: session,
            anisette: anisette,
            teamIdentifier: team)
        guard data.count <= ProvisioningProfile.maximumImportSize else {
            throw ProvisionError.badResponse
        }
        let profile: ProvisioningProfile
        do {
            profile = try ProvisioningProfile.parse(data)
        } catch {
            throw ProvisionError.badResponse
        }
        guard profile.isValid(),
            profile.signatureVerified,
            profile.matches(teamIdentifier: team),
            profile.covers(bundleIdentifier: bundleIdentifier)
        else {
            throw ProvisionError.badResponse
        }
        return profile
    }

    /// Creates a profile through Apple's documented App Store Connect API.
    /// Unlike the native QH65B2 convenience path, this route accepts explicit
    /// certificate and device resource IDs and can provision wildcard App IDs.
    public static func request(
        _ request: ProfileRequest,
        api: AppStoreConnectAPI,
        bundleIDResourceID: String,
        certificateResourceIDs: [String],
        deviceResourceIDs: [String],
        profileType: AppStoreConnectProfileType,
        teamIdentifier: String
    ) async throws -> ProvisioningProfile {
        let bundleIdentifier = request.bundleIdentifier
            .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let team = try AppleDeveloperTeamIdentifier(teamIdentifier).rawValue
        guard BundleIdentifierPolicy.isValid(bundleIdentifier),
            !bundleIDResourceID.isEmpty,
            !certificateResourceIDs.isEmpty,
            Set(certificateResourceIDs).count == certificateResourceIDs.count,
            Set(deviceResourceIDs).count == deviceResourceIDs.count,
            profileType.requiresDevices
                ? (!deviceResourceIDs.isEmpty && !request.deviceUDIDs.isEmpty
                    && deviceResourceIDs.count == request.deviceUDIDs.count)
                : (deviceResourceIDs.isEmpty && request.deviceUDIDs.isEmpty)
        else { throw ProvisionError.badResponse }

        let created = try await api.createProfile(
            name: request.displayName,
            profileType: profileType,
            bundleIDResourceID: bundleIDResourceID,
            certificateResourceIDs: certificateResourceIDs,
            deviceResourceIDs: deviceResourceIDs)
        let content: Data
        if let returned = created.profileContent {
            content = returned
        } else {
            guard let downloaded = try await api.profile(resourceID: created.resourceID).profileContent else {
                throw ProvisionError.badResponse
            }
            content = downloaded
        }
        guard content.count <= ProvisioningProfile.maximumImportSize else {
            throw ProvisionError.badResponse
        }
        let profile: ProvisioningProfile
        do {
            profile = try ProvisioningProfile.parse(content)
        } catch {
            throw ProvisionError.badResponse
        }
        guard profile.isValid(),
            profile.signatureVerified,
            profile.matches(teamIdentifier: team),
            profile.covers(bundleIdentifier: bundleIdentifier)
        else { throw ProvisionError.badResponse }

        let grantedIdentifier = profile.applicationIdentifier ?? ""
        let isWildcardGrant = grantedIdentifier.hasSuffix(".*")
        guard request.wildcard == isWildcardGrant else {
            throw ProvisionError.badResponse
        }
        if profileType.requiresDevices {
            let expected = Set(request.deviceUDIDs.map(Self.normalizedUDID))
            let actual = Set((profile.provisionedDevices ?? []).map(Self.normalizedUDID))
            guard !expected.isEmpty, expected == actual else {
                throw ProvisionError.badResponse
            }
        } else if profile.provisionedDevices?.isEmpty == false {
            throw ProvisionError.badResponse
        }
        return profile
    }

    private static func normalizedUDID(_ value: String) -> String {
        value.replacingOccurrences(of: "-", with: "").uppercased()
    }

    /// Imports a profile the user picked from Files.
    public static func `import`(contentsOf url: URL) throws -> ProvisioningProfile {
        try ProvisioningProfile.parse(Data(contentsOf: url))
    }

    /// Picks the best profile for a bundle identifier from a collection:
    /// an exact, unexpired match first, then a wildcard, preferring the
    /// one that expires soonest among equals so short-lived free-account
    /// profiles are not wasted.
    public static func bestMatch(
        in profiles: [ProvisioningProfile],
        for bundleIdentifier: String,
        now: Date = Date()
    ) -> ProvisioningProfile? {
        let matching = profiles.filter {
            $0.isValid(now: now) && $0.covers(bundleIdentifier: bundleIdentifier)
        }
        let exact = matching.filter {
            $0.applicationIdentifier
                == "\($0.applicationIdentifierPrefix ?? "").\(bundleIdentifier)"
        }
        if !exact.isEmpty {
            // Identical App IDs do not establish which profile's remaining
            // entitlements should authorize this signing operation.
            return exact.count == 1 ? exact[0] : nil
        }
        let wildcard = matching.filter { profile in
            guard let identifier = profile.applicationIdentifier,
                let prefix = profile.applicationIdentifierPrefix
            else { return false }
            let appIDPattern = identifier.dropFirst((prefix + ".").count)
            return appIDPattern.contains("*")
        }
        return wildcard.count == 1 ? wildcard[0] : nil
    }
}
