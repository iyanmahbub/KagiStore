//
//  AnisetteClientConfig.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// The client identity an Anisette server is told to speak for.
///
/// Every field here is *presentation*: the language, time zone, Xcode version
/// and client-info header a machine would send. Apple compares them against the
/// rest of the request, and `-20970` is what it answers when they disagree — so
/// this type validates the shapes it can check (a serial number is not arbitrary
/// text, a time zone must be a real one) instead of passing whatever is typed
/// straight through.
///
/// The value is `Codable` for import/export, but validation is explicit:
/// decoding accepts both the camelCase and the snake_case spellings other tools
/// write, while encoding always writes snake_case. Nothing here contains a
/// secret — the identity that matters is the ADI blob, which never enters this
/// type.
public struct AnisetteClientConfig: Sendable, Equatable, Codable {
    /// Client-info header value (`X-MMe-Client-Info`).
    public let clientInfo: String
    /// User agent sent with provisioning requests.
    public let userAgent: String
    /// Machine identifier, lowercase hex.
    public let deviceIdentifier: String
    /// Local user identifier, a UUID string.
    public let localUserID: String
    /// Device serial number, uppercase alphanumeric.
    public let serialNumber: String
    /// Routing info, lowercase hex.
    public let routingInfo: String
    /// Language tag, for example `en` or `en-US`.
    public let language: String
    /// IANA time zone identifier.
    public let timeZone: String
    /// Xcode version, for example `15.4`.
    public let xcodeVersion: String

    public init(
        clientInfo: String,
        userAgent: String,
        deviceIdentifier: String,
        localUserID: String,
        serialNumber: String,
        routingInfo: String,
        language: String,
        timeZone: String,
        xcodeVersion: String
    ) {
        self.clientInfo = clientInfo
        self.userAgent = userAgent
        self.deviceIdentifier = deviceIdentifier
        self.localUserID = localUserID
        self.serialNumber = serialNumber
        self.routingInfo = routingInfo
        self.language = language
        self.timeZone = timeZone
        self.xcodeVersion = xcodeVersion
    }

    // MARK: - Defaults

    /// The configuration a fresh install uses: a plain iOS client identity with
    /// no claim about a specific device model.
    public static let defaults = AnisetteClientConfig(
        clientInfo: "<MacBookPro18,3> <macOS;13.1;22C65> <com.apple.AuthKit/1 (com.apple.dt.Xcode/3594.4.19)>",
        userAgent: "Xcode/3594.4.19 (Macintosh; macOS 13.1)",
        deviceIdentifier: "0f1e2d3c4b5a69788796a5b4c3d2e1f0",
        localUserID: "E7C1B3A4-5D6F-4A8B-9C0D-1E2F3A4B5C6D",
        serialNumber: "F2LZ9K3QP7",
        routingInfo: "0a0b0c0d",
        language: "en",
        timeZone: "America/Los_Angeles",
        xcodeVersion: "15.4")

    /// The defaults for this build, for the "Reset to defaults" action.
    public static func resetToDefaults() -> AnisetteClientConfig {
        defaults
    }

    // MARK: - Validation

    /// A field that failed validation, with enough detail to fix it.
    public struct Violation: Sendable, Equatable, Hashable {
        public enum Field: String, Sendable, Equatable, CaseIterable {
            case clientInfo, userAgent, deviceIdentifier, localUserID, serialNumber
            case routingInfo, language, timeZone, xcodeVersion
        }

        public let field: Field
        public let detail: String

        public var title: String {
            "\(field.rawValue) is not valid"
        }
    }

    /// Every violation found, in field order. Empty means the configuration can
    /// be sent.
    public var violations: [Violation] {
        var found: [Violation] = []

        func check(
            _ field: Violation.Field, _ value: String,
            maxLength: Int, allowed: (Character) -> Bool
        ) {
            if value.isEmpty {
                found.append(Violation(field: field, detail: "is empty"))
            } else if value.count > maxLength {
                found.append(
                    Violation(field: field, detail: "is longer than \(maxLength) characters"))
            } else if !value.allSatisfy(allowed) {
                found.append(Violation(field: field, detail: "contains a character it cannot"))
            }
        }

        let asciiPrintable: (Character) -> Bool = { $0.isASCII && !$0.isNewline }
        let hex: (Character) -> Bool = { $0.isHexDigit && $0.isASCII }
        let alphanumeric: (Character) -> Bool = { $0.isASCII && ($0.isLetter || $0.isNumber) }

        check(.clientInfo, clientInfo, maxLength: 512, allowed: asciiPrintable)
        check(.userAgent, userAgent, maxLength: 512, allowed: asciiPrintable)
        check(.deviceIdentifier, deviceIdentifier, maxLength: 64, allowed: hex)
        check(.serialNumber, serialNumber, maxLength: 24, allowed: alphanumeric)
        check(.routingInfo, routingInfo, maxLength: 64, allowed: hex)

        if serialNumber.count < 8, !serialNumber.isEmpty {
            found.append(Violation(field: .serialNumber, detail: "is shorter than 8 characters"))
        }
        if !deviceIdentifier.isEmpty, deviceIdentifier.count < 16 {
            found.append(
                Violation(field: .deviceIdentifier, detail: "is shorter than 16 hex digits"))
        }
        if !routingInfo.isEmpty, routingInfo.count % 2 != 0 {
            found.append(
                Violation(field: .routingInfo, detail: "has an odd number of hex digits"))
        }
        if UUID(uuidString: localUserID) == nil {
            found.append(Violation(field: .localUserID, detail: "is not a UUID"))
        }
        if !Self.isLanguageTag(language) {
            found.append(Violation(field: .language, detail: "is not a language tag"))
        }
        if TimeZone(identifier: timeZone) == nil {
            found.append(Violation(field: .timeZone, detail: "is not an IANA time zone"))
        }
        if !Self.isVersion(xcodeVersion) {
            found.append(Violation(field: .xcodeVersion, detail: "is not a dotted version"))
        }
        return found
    }

    public var isValid: Bool {
        violations.isEmpty
    }

    /// `en`, `en-US`: letters, optionally one region.
    static func isLanguageTag(_ text: String) -> Bool {
        let parts = text.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 1 || parts.count == 2 else { return false }
        guard let language = parts.first, (2...3).contains(language.count) else { return false }
        guard language.allSatisfy({ $0.isASCII && $0.isLetter }) else { return false }
        if parts.count == 2 {
            let region = parts[1]
            guard (2...3).contains(region.count) else { return false }
            return region.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
        }
        return true
    }

    /// `15`, `15.4`, `15.4.1`.
    static func isVersion(_ text: String) -> Bool {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count) else { return false }
        return parts.allSatisfy { part in
            !part.isEmpty && part.count <= 4 && part.allSatisfy { $0.isASCII && $0.isNumber }
        }
    }

    // MARK: - Identity reset

    /// The fields a "Reset adi.pb" clears, and what it does not touch.
    public struct IdentityReset: Sendable, Equatable {
        /// The configuration after the reset: a fresh machine identity, same
        /// language, time zone and Xcode version, so nothing the user chose for
        /// presentation is thrown away.
        public let config: AnisetteClientConfig
        /// Whether the stored `adi.pb` must be deleted for this to take effect.
        public let clearsADI: Bool

        public var summary: String {
            "New machine identity generated; the stored adi.pb is cleared."
        }
    }

    /// Replaces the machine identity fields, which is what makes Apple see a new
    /// device, and reports that `adi.pb` has to go with it — a stale blob is
    /// exactly what `-29004` is about.
    public func resetIdentity(newDeviceIdentifier: String, newSerialNumber: String) -> IdentityReset {
        IdentityReset(
            config: AnisetteClientConfig(
                clientInfo: clientInfo,
                userAgent: userAgent,
                deviceIdentifier: newDeviceIdentifier,
                localUserID: localUserID,
                serialNumber: newSerialNumber,
                routingInfo: routingInfo,
                language: language,
                timeZone: timeZone,
                xcodeVersion: xcodeVersion),
            clearsADI: true)
    }

    // MARK: - Interchange

    /// Reads the interchange format, accepting camelCase and snake_case keys.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: AnyCodingKey.self)
        func string(_ names: [String], _ fallback: String) -> String {
            for name in names {
                // `decode` throws on a missing key, which is exactly the case the
                // fallback is for; an empty value is treated as absent rather than
                // overwriting a default with nothing.
                guard
                    let decoded = try? container.decode(String.self, forKey: AnyCodingKey(name))
                else { continue }
                if !decoded.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return decoded
                }
            }
            return fallback
        }
        let defaults = Self.defaults
        self.init(
            clientInfo: string(["clientInfo", "client_info"], defaults.clientInfo),
            userAgent: string(["userAgent", "user_agent"], defaults.userAgent),
            deviceIdentifier: string(
                ["deviceIdentifier", "device_identifier", "machineIdentifier"],
                defaults.deviceIdentifier),
            localUserID: string(["localUserID", "local_user_id"], defaults.localUserID),
            serialNumber: string(["serialNumber", "serial_number"], defaults.serialNumber),
            routingInfo: string(["routingInfo", "routing_info"], defaults.routingInfo),
            language: string(["language"], defaults.language),
            timeZone: string(["timeZone", "time_zone"], defaults.timeZone),
            xcodeVersion: string(["xcodeVersion", "xcode_version"], defaults.xcodeVersion))
    }

    /// Writes snake_case, which is what the tools this interoperates with read.
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: AnyCodingKey.self)
        try container.encode(clientInfo, forKey: .init("client_info"))
        try container.encode(userAgent, forKey: .init("user_agent"))
        try container.encode(deviceIdentifier, forKey: .init("device_identifier"))
        try container.encode(localUserID, forKey: .init("local_user_id"))
        try container.encode(serialNumber, forKey: .init("serial_number"))
        try container.encode(routingInfo, forKey: .init("routing_info"))
        try container.encode(language, forKey: .init("language"))
        try container.encode(timeZone, forKey: .init("time_zone"))
        try container.encode(xcodeVersion, forKey: .init("xcode_version"))
    }

    /// Pretty JSON for export, sorted so two exports of one value are equal.
    public func exportedJSON() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }

    /// Parses an exported configuration. Throws rather than defaulting missing
    /// keys silently, except where the interchange format itself omits them.
    public static func imported(from data: Data) throws -> AnisetteClientConfig {
        try JSONDecoder().decode(AnisetteClientConfig.self, from: data)
    }
}

/// A coding key built from a string, so one type can read several spellings.
struct AnyCodingKey: CodingKey, Sendable, Hashable {
    let stringValue: String
    let intValue: Int?

    init(_ string: String) {
        self.stringValue = string
        self.intValue = nil
    }

    init?(stringValue: String) {
        self.init(stringValue)
    }

    init?(intValue: Int) {
        self.stringValue = String(intValue)
        self.intValue = intValue
    }

    static func key(_ string: String) -> AnyCodingKey {
        AnyCodingKey(string)
    }
}

/// Which Anisette provider this install uses, and what switching costs.
///
/// The two modes are not equal: `remotePool` can start over on another machine
/// identity when Apple answers `-29004`, while `onDeviceADI` generates the
/// identity locally over loopback and has no second server to fall back to. The
/// mode therefore decides the retry budget handed to `AnisetteIdentityRotation`
/// as well as whether a network is needed at all.
public enum AnisetteProviderMode: String, Sendable, Codable, Equatable, CaseIterable {
    /// Talk to the configured Anisette server pool.
    case remotePool
    /// Generate the ADI blob on this device over a loopback proxy.
    case onDeviceADI

    public var title: String {
        switch self {
        case .remotePool: return "Remote Anisette servers"
        case .onDeviceADI: return "On-device ADI generator"
        }
    }

    public var summary: String {
        switch self {
        case .remotePool:
            return
                "Sign-in asks the configured servers for headers. Another machine identity is "
                + "tried when Apple rejects one."
        case .onDeviceADI:
            return
                "Sign-in asks a local generator on 127.0.0.1 for headers. No server is "
                + "contacted, and there is no second identity to fall back to."
        }
    }

    /// Whether the mode needs a working network path for Anisette itself.
    public var requiresNetwork: Bool {
        self == .remotePool
    }

    /// The retry budget for `serverCount` configured servers.
    public func rotationBudget(serverCount: Int) -> AnisetteIdentityRotation.Budget {
        switch self {
        case .remotePool:
            return AnisetteIdentityRotation.Budget(servers: max(1, serverCount))
        case .onDeviceADI:
            // One generator, one identity budget: the loopback provider cannot
            // hand out a second machine identifier mid-sign-in.
            return AnisetteIdentityRotation.Budget(servers: 1)
        }
    }

    /// What a switch from `current` to this mode requires.
    public struct Switch: Sendable, Equatable {
        /// Whether the stored `adi.pb` must be deleted.
        public let clearsADI: Bool
        /// Whether the loopback proxy has to be running before sign-in.
        public let requiresLoopbackProxy: Bool
        public let summary: String
    }

    public func switchRequirement(from current: AnisetteProviderMode) -> Switch? {
        guard current != self else { return nil }
        switch self {
        case .onDeviceADI:
            return Switch(
                clearsADI: true, requiresLoopbackProxy: true,
                summary:
                    "Switching to the on-device generator clears the stored adi.pb and needs "
                    + "the loopback proxy running.")
        case .remotePool:
            return Switch(
                clearsADI: true, requiresLoopbackProxy: false,
                summary:
                    "Switching to remote servers clears the stored adi.pb; the next sign-in "
                    + "mints one server-side.")
        }
    }
}
