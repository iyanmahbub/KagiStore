// Copyright (c) KagiStore. All rights reserved.

import Darwin
import Foundation

/// Builds a removable DNS-over-HTTPS profile for an explicitly selected resolver.
///
/// When Apple OCSP routing is enabled, only those names are sent to the configured resolver.
/// The resolver must apply a deny rule itself; an iOS DNS settings profile cannot define a DNS
/// blocklist or guarantee that a remote DoH provider refuses those names.
/// Immutable configuration plus thread-safe `UserDefaults` access keeps cross-actor use safe.
public struct DNSConfigManager: @unchecked Sendable {
    public struct PinnedHost: Sendable, Equatable, Hashable, Identifiable {
        public let host: String
        public let purpose: String
        public var id: String { host }

        public init(host: String, purpose: String) {
            self.host = host
            self.purpose = purpose
        }
    }

    public struct ProfileState: Sendable, Equatable {
        public var isInstalled: Bool
        public var lastExportedAt: Date?
        public var pinnedHostCount: Int

        public static let notInstalled = ProfileState(isInstalled: false, lastExportedAt: nil, pinnedHostCount: 0)
    }

    /// Apple OCSP and CRL responder names that can be routed to a filtering DoH resolver.
    public static let defaultPinnedHosts: [PinnedHost] = [
        PinnedHost(host: "ocsp.apple.com", purpose: "Primary OCSP responder"),
        PinnedHost(host: "ocsp2.apple.com", purpose: "Secondary OCSP responder"),
        PinnedHost(host: "crl.apple.com", purpose: "Certificate revocation lists")
    ]

    public static let defaultServerURL = "https://cloudflare-dns.com/dns-query"
    public static let defaultServerAddresses = ["1.1.1.1", "1.0.0.1"]
    public static let profileIdentifierPrefix = "com.kagistore.doh"

    private let organization: String
    private let serverURL: String
    private let serverAddresses: [String]
    private let routesAppleOCSPDomains: Bool
    private let pinnedHosts: [PinnedHost]
    private let defaults: UserDefaults

    public init(
        organization: String = "KagiStore",
        serverURL: String = DNSConfigManager.defaultServerURL,
        serverAddresses: [String] = DNSConfigManager.defaultServerAddresses,
        routesAppleOCSPDomains: Bool = false,
        pinnedHosts: [PinnedHost] = DNSConfigManager.defaultPinnedHosts,
        defaults: UserDefaults = .standard
    ) {
        self.organization = organization
        self.serverURL = serverURL
        self.serverAddresses = serverAddresses
        self.routesAppleOCSPDomains = routesAppleOCSPDomains
        self.pinnedHosts = pinnedHosts
        self.defaults = defaults
    }

    public var hosts: [PinnedHost] { pinnedHosts }
    public var isRoutingAppleOCSPDomains: Bool { routesAppleOCSPDomains }

    public func state() -> ProfileState {
        ProfileState(
            isInstalled: defaults.bool(forKey: Self.installedKey),
            lastExportedAt: defaults.object(forKey: Self.exportedKey) as? Date,
            pinnedHostCount: defaults.integer(forKey: Self.pinnedCountKey)
        )
    }

    /// Builds the iOS `com.apple.dnsSettings.managed` payload. `uuid` is injectable for snapshots.
    public func makeProfile(uuid: UUID = UUID(), createdAt: Date = .now) throws -> Data {
        try validateConfiguration()
        var settingsUUID = uuid.uuid
        settingsUUID.15 ^= 0x80
        let settingsPayloadID = UUID(uuid: settingsUUID).uuidString
        let settings: [String: Any] = makeDNSSettings()
        let payload: [String: Any] = [
            "PayloadType": "com.apple.dnsSettings.managed",
            "PayloadIdentifier": "\(Self.profileIdentifierPrefix).settings.\(settingsPayloadID)",
            "PayloadUUID": settingsPayloadID,
            "PayloadDisplayName": "KagiStore DNS over HTTPS",
            "PayloadVersion": 1,
            "DNSSettings": settings,
            "OnDemandRules": [["Action": "Connect"]]
        ]
        let profile: [String: Any] = [
            "PayloadContent": [payload],
            "PayloadDisplayName": "KagiStore DNS Privacy",
            "PayloadDescription": description,
            "PayloadIdentifier": "\(Self.profileIdentifierPrefix).\(uuid.uuidString)",
            "PayloadOrganization": organization,
            "PayloadType": "Configuration",
            "PayloadUUID": uuid.uuidString,
            "PayloadVersion": 1,
            "PayloadRemovalDisallowed": false
        ]
        do {
            return try PropertyListSerialization.data(fromPropertyList: profile, format: .xml, options: 0)
        } catch {
            throw ProfileError.encodingFailed
        }
    }

    /// Persists export metadata so the settings screen can show the most recent export.
    public func markExported(at date: Date = .now) {
        defaults.set(date, forKey: Self.exportedKey)
        defaults.set(routesAppleOCSPDomains ? pinnedHosts.count : 0, forKey: Self.pinnedCountKey)
    }

    public func markInstalled(_ installed: Bool) {
        defaults.set(installed, forKey: Self.installedKey)
    }

    /// Writes the profile into `directory` for `ShareLink`/Files export.
    public func exportProfile(to directory: URL, uuid: UUID = UUID()) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("KagiStore-DNS-Privacy-\(uuid.uuidString.prefix(8)).mobileconfig")
        try makeProfile(uuid: uuid).write(to: url, options: [.atomic, .completeFileProtection])
        markExported()
        return url
    }

    public enum ProfileError: LocalizedError, Equatable {
        case invalidServerURL
        case invalidServerAddress
        case invalidOCSPDomain
        case encodingFailed

        public var errorDescription: String? {
            switch self {
            case .invalidServerURL:
                "Enter a valid HTTPS DNS-over-HTTPS resolver URL."
            case .invalidServerAddress:
                "Provide at least one valid resolver bootstrap IP address."
            case .invalidOCSPDomain:
                "The OCSP routing list contains an invalid DNS name."
            case .encodingFailed:
                "The DNS privacy profile could not be encoded."
            }
        }
    }

    private var description: String {
        if routesAppleOCSPDomains {
            return "Removable DNS-over-HTTPS settings. " +
                "Apple OCSP names are routed to the selected resolver; its policy must block them."
        }
        return "Removable DNS-over-HTTPS settings for the selected resolver."
    }

    private func makeDNSSettings() -> [String: Any] {
        var settings: [String: Any] = [
            "DNSProtocol": "HTTPS",
            "ServerURL": serverURL,
            "ServerAddresses": serverAddresses
        ]
        if routesAppleOCSPDomains {
            settings["SupplementalMatchDomains"] = pinnedHosts.map(\.host)
            settings["SupplementalMatchDomainsNoSearch"] = true
        } else {
            settings["SupplementalMatchDomains"] = [""]
        }
        return settings
    }

    private func validateConfiguration() throws {
        guard let components = URLComponents(string: serverURL),
              components.scheme?.lowercased() == "https",
              components.host != nil,
              components.user == nil,
              components.password == nil else {
            throw ProfileError.invalidServerURL
        }
        guard !serverAddresses.isEmpty,
              serverAddresses.allSatisfy(Self.isIPAddress) else {
            throw ProfileError.invalidServerAddress
        }
        if routesAppleOCSPDomains {
            let validDomains = pinnedHosts.allSatisfy { Self.isDNSName($0.host) }
            guard !pinnedHosts.isEmpty, validDomains else { throw ProfileError.invalidOCSPDomain }
        }
    }

    private static func isIPAddress(_ address: String) -> Bool {
        var ipv4 = in_addr()
        if address.withCString({ inet_pton(AF_INET, $0, &ipv4) }) == 1 { return true }
        var ipv6 = in6_addr()
        return address.withCString({ inet_pton(AF_INET6, $0, &ipv6) }) == 1
    }

    private static func isDNSName(_ value: String) -> Bool {
        let labels = value.split(separator: ".", omittingEmptySubsequences: false)
        return labels.count >= 2 && labels.allSatisfy { label in
            !label.isEmpty && label.count <= 63 && label.first != "-" && label.last != "-"
                && label.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
        }
    }

    private static let installedKey = "dnsProfileInstalled"
    private static let exportedKey = "dnsProfileLastExport"
    private static let pinnedCountKey = "dnsProfilePinnedHostCount"
}
