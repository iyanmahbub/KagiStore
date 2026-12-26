//
//  FirstInstallationEvaluator.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Which installation route a device could take, named with the identifiers the
/// website registry uses so one vocabulary covers the app and the page.
///
/// The identifiers are checked against `docs/website/data/installation-methods.json`
/// by `scripts/check_installation_routes.py`; a route that exists in one place and
/// not the other fails the repository gate.
public enum InstallationRouteID: String, Codable, Sendable, Hashable, CaseIterable {
    case developmentBuild = "development-build"
    case testFlight = "testflight"
    case adHocOTA = "adhoc-ota"
    case localOTAServer = "local-ota-server"
    case exportIPA = "export-ipa"
    case ipswSignInstall = "ipsw-sign-install"
    case pairingFileImport = "pairing-file-import"
    case directDeviceInstall = "direct-device-install"
    case liveContainerHost = "livecontainer-host"
    case liveContainerIPAHandoff = "livecontainer-ipa-handoff"
    case jitEnable = "jit-enable"
    case refreshInstalled = "refresh-installed"
    case onDeviceSignerHandoff = "on-device-signer-handoff"

    /// Whether this route can produce a *first* installation — the app arriving on
    /// a device that does not have it — rather than maintaining one that exists.
    ///
    /// Maintenance routes are not weaker; they are simply unavailable when the app
    /// is not installed yet, and pretending otherwise is what this type prevents.
    public var canPerformFirstInstallation: Bool {
        switch self {
        case .developmentBuild, .testFlight, .adHocOTA, .onDeviceSignerHandoff:
            true
        case .localOTAServer, .exportIPA, .ipswSignInstall, .pairingFileImport,
            .directDeviceInstall, .liveContainerHost, .liveContainerIPAHandoff,
            .jitEnable, .refreshInstalled:
            false
        }
    }
}

/// What the device can actually offer, measured rather than assumed.
///
/// Every field is something the app can determine or the user can answer; nothing
/// here is a guess about a remote service.
public struct DeviceFacts: Sendable, Hashable {
    /// The major iOS version, e.g. `17`, `26`, `27`.
    public var iosMajorVersion: Int
    /// A computer the user can use right now, if any.
    public var hasComputer: Bool
    /// The Apple Account the user intends to sign with.
    public var account: AccountKind
    /// A signing app (a sideloader) already on the device, holding the user's account.
    public var hasExistingSignerApp: Bool
    /// A signing identity already imported into KagiStore.
    public var hasSigningIdentity: Bool
    /// A provisioning profile that covers this bundle identifier.
    public var hasMatchingProfile: Bool
    /// A pairing record for this device.
    public var hasPairingRecord: Bool
    /// A device transport (tunnel or lockdownd) that KagiStore can address.
    public var hasDeviceTransport: Bool

    public enum AccountKind: String, Codable, Sendable, Hashable, CaseIterable {
        case none
        case free
        case paid
    }

    public init(
        iosMajorVersion: Int,
        hasComputer: Bool = false,
        account: AccountKind = .none,
        hasExistingSignerApp: Bool = false,
        hasSigningIdentity: Bool = false,
        hasMatchingProfile: Bool = false,
        hasPairingRecord: Bool = false,
        hasDeviceTransport: Bool = false
    ) {
        self.iosMajorVersion = iosMajorVersion
        self.hasComputer = hasComputer
        self.account = account
        self.hasExistingSignerApp = hasExistingSignerApp
        self.hasSigningIdentity = hasSigningIdentity
        self.hasMatchingProfile = hasMatchingProfile
        self.hasPairingRecord = hasPairingRecord
        self.hasDeviceTransport = hasDeviceTransport
    }
}

/// One route, judged against the facts.
public struct RouteAssessment: Sendable, Hashable, Identifiable {
    public enum Availability: Sendable, Hashable {
        /// Everything this route needs is present.
        case available
        /// The route is the right shape but something is missing; the strings are
        /// what the user has to provide, phrased as prerequisites rather than errors.
        case missingPrerequisites([String])
        /// The route cannot apply to this question at all.
        case notApplicable(reason: String)
    }

    public let route: InstallationRouteID
    public let availability: Availability
    /// The prerequisites the route documents, present or not, so a screen can show
    /// the whole requirement instead of the first gap it hit.
    public let prerequisites: [String]

    public var id: String { route.rawValue }
    public var isAvailable: Bool { availability == .available }
}

/// The answer to "can this device install KagiStore right now, and how".
public enum FirstInstallationOutcome: Sendable, Hashable {
    /// A route that can install the app with what the device already has.
    case installable(RouteAssessment)
    /// No route can. `summary` states the minimum the user has to add, and `routes`
    /// carries every assessment so a screen can show the whole picture rather than
    /// only the refusal.
    case blocked(summary: String, routes: [RouteAssessment])

    public var isInstallable: Bool {
        if case .installable = self { return true }
        return false
    }
}

/// Judges every route against measured facts and reports the honest answer.
///
/// The design rule this type exists for: iOS installs a package only when something
/// holding a signing identity signed it, and on a device with no existing signer that
/// something must be reached from a computer. So the evaluator never invents a route.
/// When the facts describe a free account, no computer and no signing app, the answer
/// is `blocked` — with the two things that would unblock it, not a spinner.
public enum FirstInstallationEvaluator {
    public static func assess(_ facts: DeviceFacts) -> FirstInstallationOutcome {
        let routes = InstallationRouteID.allCases.map { assess($0, facts) }
        if let first = routes.first(where: \.isAvailable) {
            return .installable(first)
        }
        return .blocked(summary: summary(for: facts), routes: routes)
    }

    /// The minimum a user in this position has to add, in the order that costs least.
    public static func summary(for facts: DeviceFacts) -> String {
        if facts.hasComputer {
            return """
                KagiStore is not installed yet. Use a computer once: an Xcode run with your \
                Apple ID (free accounts work, with a seven-day profile), or hand a KagiStore \
                package to a signing app you install from that computer.
                """
        }
        if facts.hasExistingSignerApp {
            return """
                KagiStore is not installed yet. Open a KagiStore package in the signing app \
                already on this device; that app signs it with your Apple ID and installs it.
                """
        }
        return """
            iOS installs a package only when a signing identity signs it, and this device has \
            neither a signing app nor a computer. One of the two is required: a computer once, \
            or a signing app already on the device. No free, computer-free route exists, and \
            KagiStore will not offer a shared certificate as a substitute.
            """
    }

    /// Judged in the order a user should try them.
    public static func assess(
        _ route: InstallationRouteID,
        _ facts: DeviceFacts
    ) -> RouteAssessment {
        switch route {
        case .onDeviceSignerHandoff:
            return judge(
                route,
                ["an IPA signing app already installed on the device, with your Apple ID added to it"],
                satisfied: facts.hasExistingSignerApp)
        case .developmentBuild:
            return judge(
                route,
                ["a Mac with Xcode and your Apple ID added to it", "a cable and the device"],
                satisfied: facts.hasComputer && facts.account != .none)
        case .testFlight:
            return judge(
                route,
                ["an Apple Developer Program membership", "a Mac with Xcode"],
                satisfied: facts.hasComputer && facts.account == .paid)
        case .adhocOTA:
            return judge(
                route,
                ["a paid membership", "the device UDID registered in the team",
                 "an Ad Hoc profile that includes the device", "an HTTPS host for the package"],
                satisfied: facts.account == .paid && facts.hasMatchingProfile
                    && facts.hasDeviceTransport)
        case .localOTAServer:
            return maintenance(route, installed: facts.hasSigningIdentity && facts.hasMatchingProfile)
        case .exportIPA:
            return maintenance(route, installed: facts.hasSigningIdentity && facts.hasMatchingProfile)
        case .ipswSignInstall:
            return maintenance(route, installed: facts.hasSigningIdentity && facts.hasMatchingProfile)
        case .pairingFileImport:
            return maintenance(route, installed: facts.hasPairingRecord)
        case .directDeviceInstall:
            return maintenance(route, installed: facts.hasDeviceTransport)
        case .liveContainerHost, .liveContainerIPAHandoff, .jitEnable, .refreshInstalled:
            return maintenance(route, installed: facts.hasSigningIdentity && facts.hasMatchingProfile)
        }
    }

    private static func maintenance(
        _ route: InstallationRouteID,
        installed: Bool
    ) -> RouteAssessment {
        RouteAssessment(
            route: route,
            availability: installed
                ? .available
                : .notApplicable(reason: "KagiStore has to be installed before this route can run"),
            prerequisites: ["KagiStore already installed"])
    }

    private static func judge(
        _ route: InstallationRouteID,
        _ prerequisites: [String],
        satisfied: Bool
    ) -> RouteAssessment {
        RouteAssessment(
            route: route,
            availability: satisfied ? .available : .missingPrerequisites(prerequisites),
            prerequisites: prerequisites)
    }
}
