//
//  AppleDeveloperPortalClient.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// The Developer Portal half of a signed-in Apple ID.
///
/// GrandSlam gives a session; it does not give an App ID, a registered device or
/// a development profile. Those live behind `developerservices2.apple.com`'s
/// `QH65B2` actions, which take an XML-plist body and the machine-header
/// identity the Anisette server produced for the same client. This client is the
/// port of that contract into this codebase: the endpoint paths, the six
/// identity headers and the response shape are the ones the portal answers, and
/// the transport is the app's own `HTTPClient` so DNS pinning and size limits
/// apply as they do everywhere else.
///
/// Certificate requests use a device-only RSA key and a PKCS#10 CSR; the
/// issued leaf is accepted only after its public key matches that Keychain key.
/// Certificate renewal is intentionally not automatic: a replacement requires
/// a new CSR and the portal's certificate quota/revocation policy.
public struct AppleDeveloperPortalClient: Sendable {
    /// A team returned by the Developer Portal's account-level listTeams action.
    public struct Team: Sendable, Equatable, Identifiable {
        public enum Membership: String, Sendable, Equatable {
            case free
            case paid
            case unknown
        }

        public let teamIdentifier: String
        public let name: String
        public let type: String
        public let status: String
        public let membershipNames: [String]
        public let membership: Membership

        public var id: String { teamIdentifier }
    }

    /// One device the portal lists for the team.
    public struct Device: Sendable, Equatable, Identifiable {
        public let udid: String
        public let name: String
        public let deviceClass: String

        public var id: String { udid }

        public init(udid: String, name: String, deviceClass: String) {
            self.udid = udid
            self.name = name
            self.deviceClass = deviceClass
        }
    }

    /// One App ID the portal lists for the team.
    public struct AppID: Sendable, Equatable, Identifiable {
        public let appIDID: String
        public let identifier: String
        public let name: String

        public var id: String { appIDID }

        public init(appIDID: String, identifier: String, name: String) {
            self.appIDID = appIDID
            self.identifier = identifier
            self.name = name
        }
    }

    /// One App Group registered to a Developer Program team.
    public struct AppGroup: Sendable, Equatable, Identifiable {
        public let applicationGroup: String
        public let identifier: String
        public let name: String
        public var id: String { applicationGroup }

        public init(applicationGroup: String, identifier: String, name: String) {
            self.applicationGroup = applicationGroup
            self.identifier = identifier
            self.name = name
        }
    }

    /// A development certificate currently listed by Apple's team portal.
    /// Private keys are never returned by this inventory operation.
    public struct DevelopmentCertificate: Sendable, Equatable, Identifiable {
        public let certificateID: String?
        public let serialNumber: String?
        public let name: String
        public let status: String
        public let platform: String
        public let expirationDate: Date?

        public var id: String { certificateID ?? serialNumber ?? name }
    }

    /// A team is considered selectable only after both read-only inventory
    /// operations accepted the signed-in account's native portal token.
    public struct TeamInventory: Sendable, Equatable {
        public let teamIdentifier: String
        public let appIDs: [AppID]
        public let devices: [Device]
        /// Empty lists are valid for a new team, but do not independently prove
        /// membership. Callers must not label that state as verified.
        public let hasInventoryEvidence: Bool
    }

    /// Why a portal action did not return what was asked for.
    public enum Failure: Error, LocalizedError, Equatable {
        case noSession
        case invalidInput(String)
        case transport(String)
        /// The portal answered with its own refusal.
        case rejected(String)
        /// The portal refused the token itself (`resultCode` 1100). This is not
        /// an ordinary refusal: retrying the same action cannot help, only a new
        /// Apple ID session can, so it is classified apart and answered with a
        /// sign-in prompt instead of Apple's raw sentence.
        case sessionExpired
        /// The portal is shedding load (`503`, or `429` for rate limiting) and
        /// named — or implied — a moment before it will answer again.
        case serviceBusy(until: Date)
        case malformed(String)

        public var errorDescription: String? {
            switch self {
            case .noSession:
                "Sign in with an Apple ID before asking the developer portal for anything."
            case .invalidInput(let detail): detail
            case .transport(let detail): "The developer portal could not be reached: \(detail)"
            case .rejected(let detail): detail
            case .sessionExpired: Failure.sessionExpiredMessage
            case .serviceBusy(let until):
                "Apple's developer portal is busy. It asked for a pause, so KagiStore will try again in "
                    + Failure.countdown(to: until) + " instead of retrying now."
            case .malformed(let detail): "The developer portal answered in a shape KagiStore does not read: \(detail)"
            }
        }

        /// The one sentence every surface shows for an expired session.
        public static let sessionExpiredMessage = "Session Expired — Sign In Again"

        /// `m:ss` until `deadline`, as both the message and the countdown show it.
        public static func countdown(to deadline: Date, now: Date = Date()) -> String {
            let remaining = max(0, Int(deadline.timeIntervalSince(now).rounded(.up)))
            return String(format: "%d:%02d", remaining / 60, remaining % 60)
        }
    }

    /// The `resultCode` values the portal uses, and how an answer is classified.
    ///
    /// `resultCode` is the portal's verdict on the request, not on the app: zero
    /// means the action ran, 1100 means the token was refused and the session has
    /// to be established again, anything else is a refusal about this request
    /// (a taken App ID, a device it will not register) that carries its own
    /// explanation.
    public enum ResultCode {
        public static let success = 0
        public static let sessionExpired = 1100

        public enum Verdict: Sendable, Equatable {
            case success
            case sessionExpired
            case rejected(String)
        }

        /// Classifies one answer. A missing `resultCode` is treated as success:
        /// some actions answer with only their payload, and inventing a failure
        /// from an absent field would refuse work Apple accepted.
        public static func verdict(
            resultCode: Int?,
            userMessage: String?,
            fallbackMessage: String
        ) -> Verdict {
            guard let resultCode else { return .success }
            if resultCode == success { return .success }
            if resultCode == sessionExpired { return .sessionExpired }
            return .rejected(userMessage ?? fallbackMessage)
        }

        /// Whether the answer is the session-expired refusal.
        public static func isSessionExpired(_ code: Int?) -> Bool {
            code == sessionExpired
        }
    }

    /// One retry, and only one: a second attempt after a regenerated machine
    /// identity still failing means the Apple ID token is what expired.
    public static let sessionRefreshAttempts = 1

    /// The client identity the `QH65B2` actions are issued for.
    static let clientIdentifier = "XABBG36SBA"
    /// The Xcode build line the portal expects beside the Anisette headers.
    static let xcodeVersion = "27.0 (27A5218g)"
    /// The Apple application the developer services recognise for this session.
    static let appIdentifier = "com.apple.gs.xcode.auth"
    static let baseURL = URL(string: "https://developerservices2.apple.com")!

    private let client: any HTTPClient
    private let maximumResponseBytes: Int64

    public init(
        client: any HTTPClient = URLSessionHTTPClient(),
        maximumResponseBytes: Int64 = 4 * 1_024 * 1_024
    ) {
        self.client = client
        self.maximumResponseBytes = maximumResponseBytes
    }

    // MARK: - Reads

    /// Lists teams associated with the signed-in Apple Account. Unlike the
    /// iOS-scoped inventory actions, Apple's listTeams action is account-level.
    public func teams(
        session: AppleIDNativeSession,
        anisette: AnisetteHeaderBundle
    ) async throws -> [Team] {
        let response = try await perform(
            action: "listTeams.action",
            body: [:],
            session: session,
            anisette: anisette,
            isIOSAction: false)
        guard let entries = response["teams"] as? [[String: Any]] else {
            throw Failure.malformed("the team list contained no teams array")
        }
        return entries.compactMap { entry in
            guard let rawIdentifier = entry["teamId"] as? String,
                let identifier = try? AppleDeveloperTeamIdentifier(rawIdentifier).rawValue
            else { return nil }
            let type = (entry["type"] as? String) ?? ""
            let memberships = (entry["memberships"] as? [[String: Any]] ?? [])
                .compactMap { $0["name"] as? String }
            let membership: Team.Membership
            if ["Company/Organization", "In-House"].contains(type) {
                membership = .paid
            } else if !memberships.isEmpty {
                membership =
                    memberships.count == 1
                        && memberships[0].localizedCaseInsensitiveContains("free")
                    ? .free : .paid
            } else if type.localizedCaseInsensitiveContains("Individual") {
                // The inspected portal classification treats an Individual team
                // with no membership entries as a free Personal Team. Unknown
                // team types remain unclassified.
                membership = .free
            } else {
                membership = .unknown
            }
            return Team(
                teamIdentifier: identifier,
                name: (entry["name"] as? String) ?? identifier,
                type: type,
                status: (entry["status"] as? String) ?? "",
                membershipNames: memberships,
                membership: membership)
        }
    }

    /// Reads both App IDs and devices for a selected team ID. Team discovery
    /// is handled separately by the account-level listTeams action; inventory
    /// reads remain the authoritative check that the selected team accepts
    /// this session. Empty inventories are valid for a new team but are not
    /// independently reported as proof of membership.
    public func readTeamInventory(
        teamIdentifier: String,
        session: AppleIDNativeSession,
        anisette: AnisetteHeaderBundle
    ) async throws -> TeamInventory {
        let team = try AppleDeveloperTeamIdentifier(teamIdentifier).rawValue
        let appIDs = try await appIDs(
            session: session, anisette: anisette, teamIdentifier: team)
        let devices = try await devices(
            session: session, anisette: anisette, teamIdentifier: team)
        return TeamInventory(
            teamIdentifier: team,
            appIDs: appIDs,
            devices: devices,
            hasInventoryEvidence: !appIDs.isEmpty || !devices.isEmpty)
    }

    /// Lists development certificates visible to the selected team.
    /// The result contains public metadata only; certificate private keys remain
    /// device-local and are never requested from Apple.
    public func developmentCertificates(
        session: AppleIDNativeSession,
        anisette: AnisetteHeaderBundle,
        teamIdentifier: String
    ) async throws -> [DevelopmentCertificate] {
        let team = try AppleDeveloperTeamIdentifier(teamIdentifier).rawValue
        let response = try await perform(
            action: "listAllDevelopmentCerts.action",
            body: ["teamId": team],
            session: session,
            anisette: anisette)
        guard let entries = response["certificates"] as? [[String: Any]] else {
            throw Failure.malformed("the certificate inventory contained no certificate list")
        }
        return try entries.map { entry in
            let certificateID = (entry["certificateId"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let serialNumber = (entry["serialNumber"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard (certificateID?.isEmpty == false) || (serialNumber?.isEmpty == false) else {
                throw Failure.malformed("a development certificate entry contained no certificate ID or serial number")
            }
            let certificateType = entry["certificateType"] as? [String: Any]
            return DevelopmentCertificate(
                certificateID: certificateID?.isEmpty == false ? certificateID : nil,
                serialNumber: serialNumber?.isEmpty == false ? serialNumber : nil,
                name: (entry["name"] as? String)
                    ?? (entry["machineName"] as? String) ?? "Apple Development",
                status: (entry["status"] as? String)
                    ?? (entry["statusCode"].map { String(describing: $0) } ?? "Unknown"),
                platform: (entry["certificatePlatform"] as? String)
                    ?? (certificateType?["platform"] as? String) ?? "Unknown",
                expirationDate: entry["expirationDate"] as? Date)
        }
    }

    /// Every device the team has registered.
    public func devices(
        session: AppleIDNativeSession,
        anisette: AnisetteHeaderBundle,
        teamIdentifier: String
    ) async throws -> [Device] {
        let team = try AppleDeveloperTeamIdentifier(teamIdentifier).rawValue
        let response = try await perform(
            action: "listDevices.action",
            body: ["teamId": team],
            session: session,
            anisette: anisette)
        guard let entries = response["devices"] as? [[String: Any]] else {
            throw Failure.malformed("the device inventory contained no devices array")
        }
        return try entries.map { entry in
            guard let rawUDID = entry["deviceNumber"] as? String,
                Self.isUsableUDID(Self.normalizedUDID(rawUDID))
            else {
                throw Failure.malformed("a registered device entry contained no usable device number")
            }
            return Device(
                udid: Self.normalizedUDID(rawUDID),
                name: (entry["deviceName"] as? String)
                    ?? (entry["name"] as? String) ?? "iOS Device",
                deviceClass: (entry["deviceClass"] as? String)
                    ?? (entry["deviceType"] as? String)
                    ?? (entry["deviceModel"] as? String) ?? "")
        }
    }

    /// Every App ID the team has registered. This is the number the free
    /// account's ten-slot budget is spent against.
    public func appIDs(
        session: AppleIDNativeSession,
        anisette: AnisetteHeaderBundle,
        teamIdentifier: String
    ) async throws -> [AppID] {
        let team = try AppleDeveloperTeamIdentifier(teamIdentifier).rawValue
        let response = try await perform(
            action: "listAppIds.action",
            body: ["teamId": team],
            session: session,
            anisette: anisette)
        guard let entries = response["appIds"] as? [[String: Any]] else {
            throw Failure.malformed("the App ID inventory contained no appIds array")
        }
        return try entries.map { entry in
            guard let identifier = entry["identifier"] as? String,
                BundleIdentifierPolicy.isValid(identifier)
            else {
                throw Failure.malformed("an App ID inventory entry contained no valid bundle identifier")
            }
            return AppID(
                appIDID: (entry["appIdId"] as? String) ?? identifier,
                identifier: identifier,
                name: (entry["name"] as? String) ?? identifier)
        }
    }

    // MARK: - Writes

    /// Registers a device, or leaves an existing registration alone.
    ///
    /// The portal has no idempotent upsert, so the list is read first: a second
    /// `addDevice` for the same UDID is refused and would otherwise look like a
    /// failure to the caller.
    @discardableResult
    public func registerDevice(
        udid: String,
        name: String,
        session: AppleIDNativeSession,
        anisette: AnisetteHeaderBundle,
        teamIdentifier: String
    ) async throws -> Bool {
        let team = try AppleDeveloperTeamIdentifier(teamIdentifier).rawValue
        let normalizedUDID = Self.normalizedUDID(udid)
        guard Self.isUsableUDID(normalizedUDID) else {
            throw Failure.invalidInput("\"\(udid)\" is not a device UDID the portal will accept.")
        }
        let registered = try await devices(
            session: session, anisette: anisette, teamIdentifier: teamIdentifier)
        guard
            !registered.contains(where: {
                Self.normalizedUDID($0.udid) == normalizedUDID
            })
        else { return false }

        let safeName = Self.portalSafeName(name, fallback: "iPhone")
        _ = try await perform(
            action: "addDevice.action",
            body: [
                "teamId": team,
                "deviceNumber": normalizedUDID,
                "name": safeName,
            ],
            session: session,
            anisette: anisette)
        return true
    }

    /// Registers an App ID, spending one of the ten weekly slots.
    @discardableResult
    public func registerAppID(
        identifier: String,
        name: String,
        session: AppleIDNativeSession,
        anisette: AnisetteHeaderBundle,
        teamIdentifier: String
    ) async throws -> AppID {
        let team = try AppleDeveloperTeamIdentifier(teamIdentifier).rawValue
        let normalized = identifier.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard BundleIdentifierPolicy.isValid(normalized) else {
            throw Failure.invalidInput("\"\(identifier)\" is not a reverse-DNS bundle identifier.")
        }
        let existing = try await appIDs(
            session: session, anisette: anisette, teamIdentifier: teamIdentifier)
        if let match = existing.first(where: {
            $0.identifier.caseInsensitiveCompare(normalized) == .orderedSame
        }) {
            return match
        }

        // The local ledger is only a lower-bound estimate: it cannot see App
        // IDs created on another device, and this session does not expose a
        // verified free-versus-paid membership contract. Never block a paid
        // team (or miscount a free team's remote activity) from local history.
        // Apple's authenticated portal remains authoritative for quota refusal.
        let response = try await perform(
            action: "addAppId.action",
            body: [
                "teamId": team,
                "identifier": normalized,
                "name": Self.portalSafeName(name, fallback: "Sideloaded App"),
            ],
            session: session,
            anisette: anisette)
        AppleIDAppIDUsageLedger.recordCreated(
            bundleIdentifier: normalized, teamIdentifier: teamIdentifier)
        let entry = response["appId"] as? [String: Any]
        return AppID(
            appIDID: (entry?["appIdId"] as? String) ?? normalized,
            identifier: normalized,
            name: (entry?["name"] as? String) ?? name)
    }

    /// Deletes an App ID from the selected team. The caller must present an
    /// explicit destructive confirmation because deletion can affect existing
    /// provisioning profiles and future signing for that bundle identifier.
    @discardableResult
    public func deleteAppID(
        appID: AppID,
        session: AppleIDNativeSession,
        anisette: AnisetteHeaderBundle,
        teamIdentifier: String
    ) async throws -> Bool {
        let team = try AppleDeveloperTeamIdentifier(teamIdentifier).rawValue
        guard !appID.appIDID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            BundleIdentifierPolicy.isValid(appID.identifier)
        else {
            throw Failure.invalidInput("The selected App ID is invalid.")
        }
        _ = try await perform(
            action: "deleteAppId.action",
            body: [
                "teamId": team,
                "appIdId": appID.appIDID,
            ],
            session: session,
            anisette: anisette)
        return true
    }

    /// Lists App Groups registered to the selected team.
    public func appGroups(
        session: AppleIDNativeSession,
        anisette: AnisetteHeaderBundle,
        teamIdentifier: String
    ) async throws -> [AppGroup] {
        let team = try AppleDeveloperTeamIdentifier(teamIdentifier).rawValue
        let response = try await perform(
            action: "listApplicationGroups.action",
            body: ["teamId": team], session: session, anisette: anisette)
        guard let entries = response["applicationGroupList"] as? [[String: Any]] else {
            throw Failure.malformed("the App Group inventory contained no applicationGroupList")
        }
        return try entries.map { entry in
            guard let groupID = entry["applicationGroup"] as? String,
                Self.isPortalResourceIdentifier(groupID),
                let identifier = entry["identifier"] as? String,
                Self.isAppGroupIdentifier(identifier)
            else { throw Failure.malformed("an App Group entry contained an invalid resource or identifier") }
            return AppGroup(
                applicationGroup: groupID, identifier: identifier,
                name: (entry["name"] as? String) ?? identifier)
        }
    }

    /// Creates a team App Group, reusing an exact existing identifier.
    @discardableResult
    public func createAppGroup(
        identifier: String, name: String,
        session: AppleIDNativeSession, anisette: AnisetteHeaderBundle,
        teamIdentifier: String
    ) async throws -> AppGroup {
        let team = try AppleDeveloperTeamIdentifier(teamIdentifier).rawValue
        let normalized = identifier.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard Self.isAppGroupIdentifier(normalized) else {
            throw Failure.invalidInput("An App Group identifier must start with group. and use reverse-DNS components.")
        }
        let existing = try await appGroups(
            session: session, anisette: anisette, teamIdentifier: teamIdentifier)
        if let match = existing.first(where: {
            $0.identifier.caseInsensitiveCompare(normalized) == .orderedSame
        }) {
            return match
        }
        let response = try await perform(
            action: "addApplicationGroup.action",
            body: [
                "teamId": team, "identifier": normalized,
                "name": Self.portalSafeName(name, fallback: normalized),
            ], session: session, anisette: anisette)
        guard let entry = response["applicationGroup"] as? [String: Any],
            let groupID = entry["applicationGroup"] as? String,
            Self.isPortalResourceIdentifier(groupID),
            let returnedIdentifier = entry["identifier"] as? String,
            returnedIdentifier.caseInsensitiveCompare(normalized) == .orderedSame
        else { throw Failure.malformed("the App Group creation answer did not identify the requested group") }
        return AppGroup(
            applicationGroup: groupID, identifier: returnedIdentifier,
            name: (entry["name"] as? String) ?? name)
    }

    /// Renames a registered App Group without changing its identifier.
    public func renameAppGroup(
        _ group: AppGroup, name: String,
        session: AppleIDNativeSession, anisette: AnisetteHeaderBundle,
        teamIdentifier: String
    ) async throws {
        let team = try AppleDeveloperTeamIdentifier(teamIdentifier).rawValue
        guard Self.isPortalResourceIdentifier(group.applicationGroup),
            Self.isAppGroupIdentifier(group.identifier)
        else { throw Failure.invalidInput("The selected App Group is invalid.") }
        let current = try await appGroups(
            session: session, anisette: anisette, teamIdentifier: teamIdentifier)
        guard
            current.contains(where: {
                $0.applicationGroup == group.applicationGroup && $0.identifier == group.identifier
            })
        else {
            throw Failure.invalidInput("That App Group is no longer registered to the selected team.")
        }
        _ = try await perform(
            action: "updateApplicationGroup.action",
            body: [
                "teamId": team, "applicationGroup": group.applicationGroup,
                "identifier": group.identifier,
                "name": Self.portalSafeName(name, fallback: group.identifier),
            ], session: session, anisette: anisette)
    }

    /// Deletes an App Group only after checking the selected team's latest inventory.
    public func deleteAppGroup(
        _ group: AppGroup,
        session: AppleIDNativeSession, anisette: AnisetteHeaderBundle,
        teamIdentifier: String
    ) async throws {
        let team = try AppleDeveloperTeamIdentifier(teamIdentifier).rawValue
        guard Self.isPortalResourceIdentifier(group.applicationGroup) else {
            throw Failure.invalidInput("The selected App Group is invalid.")
        }
        let current = try await appGroups(
            session: session, anisette: anisette, teamIdentifier: teamIdentifier)
        guard current.contains(where: { $0.applicationGroup == group.applicationGroup }) else {
            throw Failure.invalidInput("That App Group is no longer registered to the selected team.")
        }
        _ = try await perform(
            action: "deleteApplicationGroup.action",
            body: ["teamId": team, "applicationGroup": group.applicationGroup],
            session: session, anisette: anisette)
    }

    /// Replaces the groups assigned to one App ID. An empty array explicitly
    /// clears the assignment; profile regeneration is a separate operation.
    public func assignAppGroups(
        _ groups: [AppGroup], to appID: AppID,
        session: AppleIDNativeSession, anisette: AnisetteHeaderBundle,
        teamIdentifier: String
    ) async throws {
        let team = try AppleDeveloperTeamIdentifier(teamIdentifier).rawValue
        guard
            Self.isPortalResourceIdentifier(appID.appIDID)
                || appID.appIDID.caseInsensitiveCompare(appID.identifier) == .orderedSame,
            BundleIdentifierPolicy.isValid(appID.identifier)
        else { throw Failure.invalidInput("The selected App ID is invalid.") }
        let registeredApps = try await appIDs(
            session: session, anisette: anisette, teamIdentifier: teamIdentifier)
        guard registeredApps.contains(where: { $0.appIDID == appID.appIDID }) else {
            throw Failure.invalidInput("That App ID is no longer registered to the selected team.")
        }
        let registeredGroups = try await appGroups(
            session: session, anisette: anisette, teamIdentifier: teamIdentifier)
        let allowed = Set(registeredGroups.map(\.applicationGroup))
        let requested = groups.map(\.applicationGroup)
        guard requested.allSatisfy({ allowed.contains($0) }),
            Set(requested).count == requested.count
        else { throw Failure.invalidInput("One or more selected App Groups are not registered to this team.") }
        _ = try await perform(
            action: "assignApplicationGroupToAppId.action",
            body: [
                "teamId": team, "appIdId": appID.appIDID,
                "applicationGroups": requested,
            ], session: session, anisette: anisette)
    }

    /// Submits a KagiStore-generated PKCS#10 request exactly once and returns
    /// Apple's request identifier for durable retry state.
    public func submitDevelopmentCertificateRequest(
        request: CertificateIssuer.PendingRequest,
        session: AppleIDNativeSession,
        anisette: AnisetteHeaderBundle,
        teamIdentifier: String,
        machineName: String = "KagiStore"
    ) async throws -> String {
        let team = try AppleDeveloperTeamIdentifier(teamIdentifier).rawValue
        guard request.teamIdentifier == team,
            !request.csrDER.isEmpty,
            request.csrDER.count <= 64 * 1_024,
            !request.keychainApplicationTag.isEmpty,
            request.keychainApplicationTag.count <= 256
        else {
            throw Failure.invalidInput("The certificate request does not belong to the selected team or is invalid.")
        }
        let pemCSR = String(
            decoding: CertificateIssuer.pemEncodedRequest(request),
            as: UTF8.self)
        let submitted = try await perform(
            action: "submitDevelopmentCSR.action",
            body: [
                "teamId": team,
                "csrContent": pemCSR,
                "machineName": Self.portalSafeName(machineName, fallback: "KagiStore"),
                "machineId": UUID().uuidString.uppercased(),
            ],
            session: session,
            anisette: anisette)
        guard let certRequest = submitted["certRequest"] as? [String: Any],
            let requestID = certRequest["certRequestId"] as? String,
            !requestID.isEmpty
        else {
            throw Failure.malformed("the certificate request answer contained no request identifier")
        }
        return requestID
    }

    /// Resolves an already-submitted CSR from the team's read-only certificate
    /// inventory. It never submits or resubmits a certificate request.
    public func resolveDevelopmentCertificate(
        request: CertificateIssuer.PendingRequest,
        requestID: String?,
        session: AppleIDNativeSession,
        anisette: AnisetteHeaderBundle,
        teamIdentifier: String
    ) async throws -> CertificateIssuer.IssuedCertificate {
        let team = try AppleDeveloperTeamIdentifier(teamIdentifier).rawValue
        guard request.teamIdentifier == team,
            !request.csrDER.isEmpty,
            !request.keychainApplicationTag.isEmpty
        else {
            throw Failure.invalidInput("The pending certificate request does not belong to the selected team.")
        }

        // Certificate creation is asynchronous at Apple's portal. Poll only
        // the read-only inventory; a delayed result never creates a duplicate.
        let waits: [Int] = [0, 2, 5]
        for (attempt, delay) in waits.enumerated() {
            if delay > 0 {
                try await Task.sleep(for: .seconds(Int64(delay)))
            }
            try Task.checkCancellation()
            let inventory = try await perform(
                action: "listAllDevelopmentCerts.action",
                body: ["teamId": team],
                session: session,
                anisette: anisette)
            guard let certificates = inventory["certificates"] as? [[String: Any]] else {
                throw Failure.malformed("the certificate inventory contained no certificate list")
            }
            for entry in certificates {
                let certificateDER: Data?
                if let data = entry["certContent"] as? Data {
                    certificateDER = data
                } else if let text = entry["certContent"] as? String {
                    certificateDER = Data(base64Encoded: text)
                } else {
                    certificateDER = nil
                }
                guard let certificateDER, !certificateDER.isEmpty else { continue }
                let issued = CertificateIssuer.IssuedCertificate(
                    certificateDER: certificateDER)
                #if canImport(Security)
                    do {
                        _ = try CertificateIssuer.makeSigningIdentity(
                            for: request,
                            issuedCertificate: issued)
                        return issued
                    } catch {
                        continue
                    }
                #else
                    throw Failure.malformed("certificate key matching is unavailable on this platform")
                #endif
            }
            if attempt == waits.count - 1 {
                break
            }
        }
        let reference = requestID.map { "Apple request \($0)" } ?? "the pending CSR"
        throw Failure.malformed(
            "\(reference) was not yet present as a certificate matching the Keychain key. KagiStore will keep the request pending and will not submit it again."
        )
    }

    /// Convenience operation for callers that do not persist intermediate state.
    /// SigningStore uses the split submit/resolve operations and persists the
    /// request ID between them to make retries safe across relaunches.
    public func issueDevelopmentCertificate(
        request: CertificateIssuer.PendingRequest,
        session: AppleIDNativeSession,
        anisette: AnisetteHeaderBundle,
        teamIdentifier: String,
        machineName: String = "KagiStore"
    ) async throws -> CertificateIssuer.IssuedCertificate {
        let requestID = try await submitDevelopmentCertificateRequest(
            request: request,
            session: session,
            anisette: anisette,
            teamIdentifier: teamIdentifier,
            machineName: machineName)
        return try await resolveDevelopmentCertificate(
            request: request,
            requestID: requestID,
            session: session,
            anisette: anisette,
            teamIdentifier: teamIdentifier)
    }

    /// Revokes one certificate the account issued.
    ///
    /// The free-account allowance is limited in certificates as well as App IDs,
    /// and the portal refuses a *new* certificate once the allowance is spent
    /// with a sentence that names no remedy. Revoking the old one from here is
    /// that remedy, so the screen can offer it next to the certificate.
    @discardableResult
    public func revokeCertificate(
        certificateID: String? = nil,
        serialNumber: String? = nil,
        session: AppleIDNativeSession,
        anisette: AnisetteHeaderBundle,
        teamIdentifier: String
    ) async throws -> Bool {
        let team = try AppleDeveloperTeamIdentifier(teamIdentifier).rawValue
        let normalizedID = certificateID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedSerial = serialNumber?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard normalizedID?.isEmpty == false || normalizedSerial?.isEmpty == false else {
            throw Failure.invalidInput("A certificate ID or serial number is required to revoke it.")
        }
        var body: [String: Any] = ["teamId": team]
        // The QH65B2 development-certificate action identifies the certificate
        // by serial number. Use the ID only for older inventory rows without one.
        if let normalizedSerial, !normalizedSerial.isEmpty {
            body["serialNumber"] = normalizedSerial
        } else if let normalizedID, !normalizedID.isEmpty {
            body["certificateId"] = normalizedID
        }
        let response = try await perform(
            action: "revokeDevelopmentCert.action",
            body: body,
            session: session,
            anisette: anisette)
        // A successful revoke answers with the certificate it removed; a portal
        // that answered 200 without a payload still means the request stood.
        if let revoked = response["certificates"] as? [[String: Any]],
            !revoked.isEmpty
        {
            return true
        }
        return response["resultCode"] == nil || (response["resultCode"] as? Int) == ResultCode.success
    }

    /// Downloads the seven-day development profile for one App ID.
    ///
    /// The profile is the portal's own CMS blob; it is returned unparsed so the
    /// app's existing `ProvisioningProfile` verification decides whether it is
    /// usable rather than this client trusting what it downloaded.
    public func developmentProfile(
        bundleIdentifier: String,
        appName: String,
        session: AppleIDNativeSession,
        anisette: AnisetteHeaderBundle,
        teamIdentifier: String
    ) async throws -> Data {
        let team = try AppleDeveloperTeamIdentifier(teamIdentifier).rawValue
        let appID = try await registerAppID(
            identifier: bundleIdentifier,
            name: appName,
            session: session,
            anisette: anisette,
            teamIdentifier: teamIdentifier)
        return try await teamProvisioningProfile(
            appID: appID,
            session: session,
            anisette: anisette,
            teamIdentifier: teamIdentifier)
    }

    /// Downloads the team provisioning profile for an already-registered App ID
    /// without creating or changing the App ID itself.
    public func teamProvisioningProfile(
        appID: AppID,
        session: AppleIDNativeSession,
        anisette: AnisetteHeaderBundle,
        teamIdentifier: String
    ) async throws -> Data {
        let team = try AppleDeveloperTeamIdentifier(teamIdentifier).rawValue
        guard
            (Self.isPortalResourceIdentifier(appID.appIDID)
                || appID.appIDID.caseInsensitiveCompare(appID.identifier) == .orderedSame),
            BundleIdentifierPolicy.isValid(appID.identifier)
        else { throw Failure.invalidInput("The selected App ID is invalid.") }
        let response = try await perform(
            action: "downloadTeamProvisioningProfile.action",
            body: ["teamId": team, "appIdId": appID.appIDID],
            session: session,
            anisette: anisette)
        guard let profile = response["provisioningProfile"] as? [String: Any] else {
            throw Failure.malformed("the answer carried no provisioning profile")
        }
        let encoded: Data?
        if let data = profile["encodedProfile"] as? Data {
            encoded = data
        } else if let base64 = profile["encodedProfile"] as? String {
            let compact = base64.filter { !$0.isWhitespace }
            encoded = Data(base64Encoded: String(compact))
        } else {
            encoded = nil
        }
        guard let encoded, !encoded.isEmpty,
            encoded.count <= ProvisioningProfile.maximumImportSize
        else { throw Failure.malformed("the answer carried no valid provisioning profile data") }
        return encoded
    }

    /// Reads the App Groups granted by the App ID's current team profile.
    /// The CMS signature, team, bundle identifier and validity are verified
    /// before any entitlement is used as an assignment baseline.
    public func appGroupIdentifiers(
        appID: AppID,
        session: AppleIDNativeSession,
        anisette: AnisetteHeaderBundle,
        teamIdentifier: String
    ) async throws -> [String] {
        let data = try await teamProvisioningProfile(
            appID: appID,
            session: session,
            anisette: anisette,
            teamIdentifier: teamIdentifier)
        let profile: ProvisioningProfile
        do {
            profile = try ProvisioningProfile.parse(data)
        } catch {
            throw Failure.malformed("the App ID profile could not be parsed")
        }
        guard profile.isValid(),
            profile.signatureVerified,
            profile.matches(teamIdentifier: teamIdentifier),
            profile.covers(bundleIdentifier: appID.identifier)
        else {
            throw Failure.malformed("the App ID profile is not a verified grant for this team and bundle identifier")
        }
        let values = profile.entitlements["com.apple.security.application-groups"] as? [String] ?? []
        guard values.allSatisfy(Self.isAppGroupIdentifier) else {
            throw Failure.malformed("the App ID profile contains an invalid App Group entitlement")
        }
        return Array(Set(values)).sorted()
    }

    // MARK: - Transport

    /// One `QH65B2` action: XML-plist body, identity headers, plist answer.
    func perform(
        action: String,
        body: [String: Any],
        session: AppleIDNativeSession,
        anisette: AnisetteHeaderBundle,
        isIOSAction: Bool = true
    ) async throws -> [String: Any] {
        guard !session.portalCredentials.isExpired() else {
            StoreLog.shared.notice("portal.session", "Developer portal request blocked because the saved session is expired.")
            throw Failure.sessionExpired
        }
        let servicePath = isIOSAction ? "ios/\(action)" : action
        guard
            let url = URL(
                string: "/services/QH65B2/\(servicePath)?clientId=\(Self.clientIdentifier)",
                relativeTo: Self.baseURL)
        else {
            throw Failure.invalidInput("Invalid Apple Developer Portal endpoint.")
        }
        var payload = body
        payload["clientId"] = Self.clientIdentifier
        payload["protocolVersion"] = "QH65B2"
        payload["requestId"] = UUID().uuidString.uppercased()

        let xmlBody: Data
        do {
            xmlBody = try PropertyListSerialization.data(
                fromPropertyList: payload, format: .xml, options: 0)
        } catch {
            throw Failure.invalidInput("The request body could not be encoded.")
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = xmlBody
        request.timeoutInterval = 30
        for (name, value) in Self.headers(session: session, anisette: anisette) {
            request.setValue(value, forHTTPHeaderField: name)
        }

        // A busy portal is remembered process-wide: sending another request
        // during the pause is what keeps a shed in place, so it is refused here
        // before the network is touched at all.
        if let deadline = await ServiceBusyCooldown.shared.deadline() {
            StoreLog.shared.notice("portal.cooldown", "Developer portal request deferred by the active service cooldown.")
            throw Failure.serviceBusy(until: deadline)
        }

        let data: Data
        let response: HTTPURLResponse
        do {
            (data, response) = try await client.data(
                for: request, maximumSize: maximumResponseBytes)
        } catch {
            StoreLog.shared.capture(
                error, category: "apple-account.portal.network", context: "Developer Portal HTTP transport")
            throw Failure.transport(error.localizedDescription)
        }
        // The diagnostic screen shows these two facts for every call: the status
        // the portal returned and the verdict it put in the body. Neither carries
        // a token, so both can be logged verbatim.
        StoreLog.shared.info("portal", "\(action) → HTTP \(response.statusCode)")
        guard (200..<300).contains(response.statusCode) else {
            if response.statusCode == 503 || response.statusCode == 429 {
                let requested = ServiceBusyCooldown.retryAfterSeconds(
                    from: response.value(forHTTPHeaderField: "Retry-After"))
                let deadline = await ServiceBusyCooldown.shared.pause(requested: requested)
                StoreLog.shared.notice("portal", "\(action) → HTTP \(response.statusCode); paused until \(deadline)")
                throw Failure.serviceBusy(until: deadline)
            }
            StoreLog.shared.error("portal.http", "\(action) → rejected HTTP \(response.statusCode)")
            throw Failure.rejected(
                "The developer portal answered HTTP \(response.statusCode) for \(action).")
        }
        await ServiceBusyCooldown.shared.resume()

        let parsed: Any
        do {
            parsed = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        } catch {
            StoreLog.shared.capture(
                error, category: "apple-account.portal.response", context: "Decode Developer Portal property list")
            throw Failure.malformed("the answer was not a property list")
        }
        guard let dictionary = parsed as? [String: Any] else {
            StoreLog.shared.error("portal.response", "Developer Portal response was not a dictionary.")
            throw Failure.malformed("the answer was not a dictionary")
        }
        let resultCode = dictionary["resultCode"] as? Int
        StoreLog.shared.log(
            ResultCode.isSessionExpired(resultCode) ? .notice : (resultCode == 0 ? .debug : .error),
            category: "portal",
            "\(action) → resultCode \(resultCode.map { String($0) } ?? "none")")
        switch ResultCode.verdict(
            resultCode: resultCode,
            userMessage: (dictionary["userString"] as? String)
                ?? (dictionary["resultString"] as? String),
            fallbackMessage: "The developer portal refused \(action) with code \(resultCode ?? -1)."
        ) {
        case .success: return dictionary
        case .sessionExpired: throw Failure.sessionExpired
        case .rejected(let detail): throw Failure.rejected(detail)
        }
    }

    /// The identity headers a `QH65B2` action is signed with.
    ///
    /// The Anisette machine headers have to travel with the exact client identity
    /// they were generated for, so the client info and user agent come from the
    /// bundle rather than a constant.
    static func headers(
        session: AppleIDNativeSession,
        anisette: AnisetteHeaderBundle
    ) -> [String: String] {
        var headers = anisette.headers
        headers["Content-Type"] = "text/x-xml-plist"
        headers["Accept"] = "text/x-xml-plist"
        headers["User-Agent"] = anisette.userAgent
        headers["X-MMe-Client-Info"] = anisette.clientInfo
        headers["X-Xcode-Version"] = xcodeVersion
        headers["X-Apple-App-Info"] = appIdentifier
        headers["X-Apple-I-Identity-Id"] = session.portalCredentials.accountIdentifier.adsid
        // GrandSlam returns the opaque token; the portal expects it raw.
        headers["X-Apple-GS-Token"] = session.portalCredentials.developerToken
        headers["Accept-Language"] = "en-us"
        return headers
    }

    // MARK: - Validation

    static func isPortalResourceIdentifier(_ value: String) -> Bool {
        (1...128).contains(value.utf8.count)
            && value.utf8.allSatisfy {
                (48...57).contains($0) || (65...90).contains($0)
                    || (97...122).contains($0) || $0 == 45 || $0 == 46 || $0 == 95
            }
    }

    static func isAppGroupIdentifier(_ value: String) -> Bool {
        let components = value.split(separator: ".", omittingEmptySubsequences: false)
        guard value.utf8.count <= 255, components.count >= 3,
            String(components[0]).caseInsensitiveCompare("group") == .orderedSame
        else { return false }
        return components.dropFirst().allSatisfy { component in
            !component.isEmpty && component.first != "-" && component.last != "-"
                && component.utf8.allSatisfy {
                    (48...57).contains($0) || (65...90).contains($0)
                        || (97...122).contains($0) || $0 == 45
                }
        }
    }

    static func normalizedUDID(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "-", with: "")
            .uppercased()
    }

    static func isUsableUDID(_ value: String) -> Bool {
        guard (16...128).contains(value.count) else { return false }
        return value.allSatisfy { character in
            character.isASCII && (character.isHexDigit || character == "-")
        }
    }

    /// The portal accepts letters, digits and spaces in a display name.
    static func portalSafeName(_ value: String, fallback: String) -> String {
        let cleaned = value.unicodeScalars.filter {
            CharacterSet.alphanumerics.contains($0) || $0 == " "
        }
        let text = String(String.UnicodeScalarView(cleaned))
            .trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? fallback : text
    }
}
