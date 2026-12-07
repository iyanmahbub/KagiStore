// Copyright (c) KagiStore. All rights reserved.

import Foundation

/// Declarative builder for an anti-revoke DNS profile that pins Apple's OCSP and developer hosts.
///
/// iOS cannot install a DNS configuration silently, so this manager produces a signed-free
/// `.mobileconfig` payload the user installs manually from Settings, plus the exact HTTPS
/// records it will pin while the profile is active.
public struct DNSConfigManager: Sendable {
    public struct PinnedHost: Sendable, Equatable, Hashable, Identifiable {
        public let host: String
        public let purpose: String
        public let address: String

        public var id: String { host }

        public init(host: String, purpose: String, address: String = "0.0.0.0") {
            self.host = host
            self.purpose = purpose
            self.address = address
        }
    }

    public struct ProfileState: Sendable, Equatable {
        public var isInstalled: Bool
        public var lastExportedAt: Date?
        public var pinnedHostCount: Int

        public static let notInstalled = ProfileState(isInstalled: false, lastExportedAt: nil, pinnedHostCount: 0)
    }

    /// Apple endpoints that drive OCSP revocation checks and developer device registration.
    public static let defaultPinnedHosts: [PinnedHost] = [
        PinnedHost(host: "ocsp.apple.com", purpose: "OCSP revocation responses"),
        PinnedHost(host: "ocsp2.apple.com", purpose: "Secondary OCSP responder"),
        PinnedHost(host: "crl.apple.com", purpose: "Certificate revocation lists"),
        PinnedHost(host: "developerservices2.apple.com", purpose: "Developer certificate issuance"),
        PinnedHost(host: "gsa.apple.com", purpose: "GrandSlam authentication")
    ]

    public static let profileIdentifierPrefix = "com.kagistore.antirevoke"

    private let organization: String
    private let pinnedHosts: [PinnedHost]
    private let defaults: UserDefaults

    public init(
        organization: String = "KagiStore",
        pinnedHosts: [PinnedHost] = DNSConfigManager.defaultPinnedHosts,
        defaults: UserDefaults = .standard
    ) {
        self.organization = organization
        self.pinnedHosts = pinnedHosts
        self.defaults = defaults
    }

    public var hosts: [PinnedHost] { pinnedHosts }

    public func state() -> ProfileState {
        ProfileState(
            isInstalled: defaults.bool(forKey: Self.installedKey),
            lastExportedAt: defaults.object(forKey: Self.exportedKey) as? Date,
            pinnedHostCount: defaults.integer(forKey: Self.pinnedCountKey)
        )
    }

    /// Builds the `.mobileconfig` payload; `uuid` is injectable so snapshot tests stay deterministic.
    public func makeProfile(uuid: UUID = UUID(), createdAt: Date = .now) -> Data {
        let identifiers = pinnedHosts.map { host in
            "<dict><key>DNSDomainMatch</key><string>\(escape(host.host))</string>" +
                "<key>DNSProxyUUID</key><string>\(uuid.uuidString)</string>" +
                "<key>DNSSearchDomainMatch</key><array><string>\(escape(host.host))</string></array></dict>"
        }.joined()
        let payload = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
          <key>PayloadContent</key>
          <array>
            <dict>
              <key>PayloadType</key><string>com.apple.dnsSettings.managed</string>
              <key>PayloadIdentifier</key><string>\(Self.profileIdentifierPrefix).dns.\(uuid.uuidString)</string>
              <key>PayloadUUID</key><string>\(uuid.uuidString)</string>
              <key>PayloadDisplayName</key><string>KagiStore Anti-Revoke</string>
              <key>PayloadVersion</key><integer>1</integer>
              <key>DNSSettings</key>
              <dict>
                <key>DNSProtocol</key><string>HTTPS</string>
                <key>ServerURL</key><string>https://\(pinnedHosts.first?.address ?? "0.0.0.0")/dns-query</string>
                <key>ServerAddresses</key><array><string>\(pinnedHosts.first?.address ?? "0.0.0.0")</string></array>
              </dict>
              <key>OnDemandRules</key>
              <array><dict><key>Action</key><string>Connect</string></dict></array>
            </dict>
            <dict>
              <key>PayloadType</key><string>com.apple.dnsSettings.hosts</string>
              <key>PayloadIdentifier</key><string>\(Self.profileIdentifierPrefix).hosts.\(uuid.uuidString)</string>
              <key>PayloadUUID</key><string>\(uuid.uuidString)</string>
              <key>PayloadDisplayName</key><string>KagiStore Pinned Hosts</string>
              <key>PayloadVersion</key><integer>1</integer>
              <key>Hosts</key><array>\(identifiers)</array>
            </dict>
          </array>
          <key>PayloadDisplayName</key><string>KagiStore Anti-Revoke DNS</string>
          <key>PayloadDescription</key><string>Keeps signed development profiles from failing OCSP while the profile is installed.</string>
          <key>PayloadIdentifier</key><string>\(Self.profileIdentifierPrefix).\(uuid.uuidString)</string>
          <key>PayloadOrganization</key><string>\(escape(organization))</string>
          <key>PayloadType</key><string>Configuration</string>
          <key>PayloadUUID</key><string>\(uuid.uuidString)</string>
          <key>PayloadVersion</key><integer>1</integer>
          <key>PayloadRemovalDisallowed</key><false/>
          <key>ConsentText</key><dict><key>default</key><string>Installing this profile redirects \
          \(pinnedHosts.count) Apple certification hosts through the local resolver.</string></dict>
        </dict>
        </plist>
        """
        return Data(payload.utf8)
    }

    /// Persists export metadata so the console can show install status between launches.
    public func markExported(at date: Date = .now) {
        defaults.set(date, forKey: Self.exportedKey)
        defaults.set(pinnedHosts.count, forKey: Self.pinnedCountKey)
    }

    public func markInstalled(_ installed: Bool) {
        defaults.set(installed, forKey: Self.installedKey)
    }

    /// Writes the profile into `directory` and returns the file URL for `ShareLink`/Files export.
    public func exportProfile(to directory: URL, uuid: UUID = UUID()) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("KagiStore-AntiRevoke-\(uuid.uuidString.prefix(8)).mobileconfig")
        try makeProfile(uuid: uuid).write(to: url, options: [.atomic, .completeFileProtection])
        markExported()
        return url
    }

    private func escape(_ value: String) -> String {
        value
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    private static let installedKey = "dnsProfileInstalled"
    private static let exportedKey = "dnsProfileLastExport"
    private static let pinnedCountKey = "dnsProfilePinnedHostCount"
}
