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
/// by `scripts/check_installation_routes.py`, and that script also asserts that none of
/// them is re-declared in the app layer.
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

    /// The name a screen shows. The site's registry carries the long form; this is
    /// short enough for a row.
    public var displayName: String {
        switch self {
        case .developmentBuild: "Xcode development build"
        case .testFlight: "TestFlight"
        case .adHocOTA: "Ad Hoc over the air"
        case .localOTAServer: "Local OTA server"
        case .exportIPA: "Signed IPA export"
        case .ipswSignInstall: "Sign and install a package"
        case .pairingFileImport: "Computer-generated pairing file"
        case .directDeviceInstall: "Direct device install"
        case .liveContainerHost: "LiveContainer host"
        case .liveContainerIPAHandoff: "Hand an IPA to LiveContainer"
        case .jitEnable: "Enable JIT"
        case .refreshInstalled: "Refresh an installed app"
        case .onDeviceSignerHandoff: "Hand the package to a signing app"
        }
    }

    /// What the user does next if this route is the one they want. An actionable
    /// sentence, not a restatement of the prerequisite.
    public var nextStep: String {
        switch self {
        case .developmentBuild:
            "On a Mac, open the project in Xcode, sign it with your Apple ID, and run it on this device over a cable."
        case .testFlight:
            "Create the app record in App Store Connect, upload and process a build, enable TestFlight distribution, then install it on this device."
        case .adHocOTA:
            "On a Mac, Windows or Linux computer, register this device with your paid team, build an Ad Hoc package, and open its HTTPS install link in Safari."
        case .onDeviceSignerHandoff:
            "Download a KagiStore package, then open it in the signing app that is already on this device."
        case .localOTAServer, .exportIPA, .ipswSignInstall, .refreshInstalled:
            "Open Installation in KagiStore once it is installed, and sign the package with an imported identity."
        case .pairingFileImport:
            "Open Device Center and import the pairing record you generated on a computer."
        case .directDeviceInstall:
            "Open Device Center and connect a device transport first."
        case .liveContainerHost, .liveContainerIPAHandoff:
            "Sign a LiveContainer build, open it in KagiStore, and hand packages to it from there."
        case .jitEnable:
            "Open Tools and attach a debug-enabled signed app to the device transport."
        }
    }
}

/// What the device can offer, or — when a fact cannot be established — that it is not
/// known. An unknown fact is never treated as true: a screen must ask rather than assume.
///
/// `nil` means unknown throughout. `iosMajorVersion` is always known, because the
/// process runs on the device.
public struct DeviceFacts: Sendable, Hashable {
    public var iosMajorVersion: Int
    /// Whether the user can reach a computer now. Not detectable; answered by the user.
    public var hasComputer: Bool?
    /// Whether the available computer is a Mac with Xcode. Unknown until the user answers.
    public var hasMacWithXcode: Bool?
    /// Whether an Apple ID is available, independently of whether its membership is paid.
    public var hasAppleID: Bool?
    /// Whether iOS Developer Mode is enabled for development-signed builds.
    public var hasDeveloperMode: Bool?
    /// The account membership tier. `nil` when the tier is not established.
    public var account: AccountKind?
    /// Whether a trusted KagiStore IPA is ready for the existing signer app.
    public var hasInstallablePackage: Bool?
    /// Whether App Store Connect has a processed build available to distribute in TestFlight.
    public var hasTestFlightBuildReady: Bool?
    /// Whether a signing app is already on this device. Not detectable: other apps are
    /// sandboxed and `canOpenURL` needs a declared scheme plus a cooperating app, so this
    /// is answered by the user rather than guessed.
    public var hasExistingSignerApp: Bool?
    /// A signing identity imported into KagiStore.
    public var hasSigningIdentity: Bool?
    /// A valid profile covers the KagiStore bundle identifier and the user confirms its device UDID.
    public var hasMatchingProfile: Bool?
    /// A usable Apple Distribution identity whose certificate and team match the Ad Hoc profile.
    public var hasMatchingAdHocIdentity: Bool?
    /// A trusted IPA and its install manifest are published on an HTTPS host.
    public var hasAdHocDeliveryReady: Bool?
    /// A pairing record for this device.
    public var hasPairingRecord: Bool?
    /// A device transport KagiStore can address.
    public var hasDeviceTransport: Bool?

    public enum AccountKind: String, Codable, Sendable, Hashable, CaseIterable {
        case none
        case free
        case paid
    }

    public init(
        iosMajorVersion: Int,
        hasComputer: Bool? = nil,
        hasMacWithXcode: Bool? = nil,
        hasAppleID: Bool? = nil,
        hasDeveloperMode: Bool? = nil,
        account: AccountKind? = nil,
        hasExistingSignerApp: Bool? = nil,
        hasInstallablePackage: Bool? = nil,
        hasTestFlightBuildReady: Bool? = nil,
        hasSigningIdentity: Bool? = nil,
        hasMatchingProfile: Bool? = nil,
        hasMatchingAdHocIdentity: Bool? = nil,
        hasAdHocDeliveryReady: Bool? = nil,
        hasPairingRecord: Bool? = nil,
        hasDeviceTransport: Bool? = nil
    ) {
        self.iosMajorVersion = iosMajorVersion
        self.hasComputer = hasComputer
        self.hasMacWithXcode = hasMacWithXcode
        self.hasAppleID = hasAppleID
        self.hasDeveloperMode = hasDeveloperMode
        self.account = account
        self.hasExistingSignerApp = hasExistingSignerApp
        self.hasInstallablePackage = hasInstallablePackage
        self.hasTestFlightBuildReady = hasTestFlightBuildReady
        self.hasSigningIdentity = hasSigningIdentity
        self.hasMatchingProfile = hasMatchingProfile
        self.hasMatchingAdHocIdentity = hasMatchingAdHocIdentity
        self.hasAdHocDeliveryReady = hasAdHocDeliveryReady
        self.hasPairingRecord = hasPairingRecord
        self.hasDeviceTransport = hasDeviceTransport
    }
}

/// One route, judged against the facts.
public struct RouteAssessment: Sendable, Hashable, Identifiable {
    public enum Availability: Sendable, Hashable {
        /// Everything this route needs is present.
        case available
        /// The route is the right shape but something is missing; the strings are what
        /// the user has to provide, phrased as prerequisites rather than errors.
        case missingPrerequisites([String])
        /// A fact this route depends on is not established. Nothing is assumed.
        case undetermined([String])
        /// The route cannot apply to this question at all.
        case notApplicable(reason: String)
    }

    public let route: InstallationRouteID
    public let availability: Availability
    /// Every prerequisite the route has, present or not, so a screen can show the whole
    /// requirement instead of only the first gap.
    public let prerequisites: [String]

    public var id: String { route.rawValue }
    public var isAvailable: Bool { availability == .available }

    /// What the user should do about this route, given how it was judged.
    public var nextStep: String {
        switch availability {
        case .available:
            route.nextStep
        case .missingPrerequisites:
            "What is missing: " + route.nextStep
        case .undetermined:
            "Answer the questions above; \(route.displayName.lowercased()) depends on them."
        case .notApplicable:
            "Not a first installation. \(route.nextStep)"
        }
    }
}

/// The answer to "can this device install KagiStore right now, and how".
public enum FirstInstallationOutcome: Sendable, Hashable {
    /// A route that can install the app with what the device already has.
    case installable(RouteAssessment)
    /// No route can, and no fact is missing that could change the answer.
    case blocked(summary: String, routes: [RouteAssessment])
    /// No route can *yet*: at least one fact is unknown. The screen asks instead of
    /// asserting a refusal the facts do not support.
    case needsAnswers(summary: String, routes: [RouteAssessment])

    public var isInstallable: Bool {
        if case .installable = self { return true }
        return false
    }

    public var summary: String {
        switch self {
        case let .installable(assessment): "Install with \(assessment.route.displayName)."
        case let .blocked(text, _), let .needsAnswers(text, _): text
        }
    }

    public var routes: [RouteAssessment] {
        switch self {
        case let .installable(assessment): [assessment]
        case let .blocked(_, routes), let .needsAnswers(_, routes): routes
        }
    }
}

/// Judges every route against measured facts and reports the honest answer.
///
/// The rule this type exists for: iOS installs a package only when something holding a
/// signing identity signed it, and on a device with no existing signer that something
/// must be reached from a computer. So the evaluator never invents a route, and it never
/// fills an unmeasured fact with `true`. When the facts are unknown the answer is
/// `needsAnswers`; when they say "free account, no computer, no signer" it is `blocked`,
/// naming the two ways out.
public enum FirstInstallationEvaluator {
    public static func assess(_ facts: DeviceFacts) -> FirstInstallationOutcome {
        let routes = InstallationRouteID.allCases.map { assess($0, facts) }
        if let first = routes.first(where: \.isAvailable) {
            return .installable(first)
        }
        let undetermined = routes.contains {
            if case .undetermined = $0.availability { return true }
            return false
        }
        let summary = summary(for: facts)
        return undetermined
            ? .needsAnswers(summary: summary, routes: routes)
            : .blocked(summary: summary, routes: routes)
    }

    /// The minimum a user in this position has to add, in the order that costs least.
    public static func summary(for facts: DeviceFacts) -> String {
        if facts.hasComputer == true {
            if facts.hasMacWithXcode == true {
                if facts.hasAppleID == false {
                    return "A Mac with Xcode is available, but an Apple ID is still needed to sign the development build."
                }
                if facts.hasAppleID == nil {
                    return "A Mac with Xcode is available. Confirm that you have an Apple ID to sign the development build."
                }
                if facts.hasDeveloperMode == false {
                    return
                        "A Mac and Apple ID are available, but Developer Mode must be enabled on this iPhone before an Xcode build can launch."
                }
                if facts.hasDeveloperMode == nil {
                    return "A Mac and Apple ID are available. Confirm that Developer Mode is enabled on this iPhone."
                }
                return """
                    KagiStore is not installed yet. A Mac with Xcode can install a development build
                    using a free or paid Apple ID. A paid team can also prepare an Ad Hoc OTA package.
                    """
            }
            if facts.hasMacWithXcode == false {
                return """
                    KagiStore is not installed yet. Windows or Linux can prepare an Ad Hoc OTA package,
                    but that route requires a paid Apple Developer membership and a profile covering this device.
                    """
            }
            return """
                A computer is available. Confirm whether it is a Mac with Xcode: that route accepts a free Apple ID.
                Ad Hoc OTA works from supported desktop platforms but requires paid membership and a device profile.
                """
        }
        if facts.hasExistingSignerApp == true {
            if facts.hasInstallablePackage == false {
                return "A signing app is ready, but you still need a trusted KagiStore IPA file to open in it."
            }
            if facts.hasInstallablePackage == nil {
                return "A signing app is ready. Confirm that you already have a trusted KagiStore IPA file to open in it."
            }
            return """
                KagiStore is not installed yet. Open the trusted KagiStore IPA in the signing app
                already on this device; that app signs it with your Apple ID and installs it.
                """
        }
        if facts.hasComputer == nil || facts.hasExistingSignerApp == nil {
            return """
                Two facts decide this: whether you can reach a computer, and whether a signing
                app is already on this device. iOS installs a package only when a signing
                identity signed it, so one of the two is required. Answer both and this screen
                will tell you which route applies.
                """
        }
        return """
            iOS installs a package only when a signing identity signs it, and this device has
            neither a signing app nor a computer. One of the two is required: a computer once,
            or a signing app already on the device. No free, computer-free route exists, and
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
                [
                    Requirement("a signing app already on this device with your Apple ID configured", facts.hasExistingSignerApp),
                    Requirement("a trusted KagiStore IPA file ready to open in that app", facts.hasInstallablePackage),
                ])
        case .developmentBuild:
            return judge(
                route,
                [
                    Requirement("a Mac with Xcode", macWithXcodeFact(facts)),
                    Requirement("an Apple ID to sign with", facts.hasAppleID),
                    Requirement("Developer Mode enabled on this iPhone", facts.hasDeveloperMode),
                ])
        case .testFlight:
            return judge(
                route,
                [
                    Requirement("a Mac with Xcode", macWithXcodeFact(facts)),
                    Requirement(
                        "an Apple Developer Program membership",
                        facts.account.map { $0 == .paid }),
                    Requirement("a processed App Store Connect build available in TestFlight", facts.hasTestFlightBuildReady),
                ])
        case .adHocOTA:
            return judge(
                route,
                [
                    Requirement("a computer to register the device and publish the Ad Hoc package", facts.hasComputer),
                    Requirement(
                        "an Apple Developer Program membership",
                        facts.account.map { $0 == .paid }),
                    Requirement(
                        "a verified Ad Hoc profile covering this device UDID and bundle identifier",
                        facts.hasMatchingProfile),
                    Requirement(
                        "an unexpired Apple Distribution identity with a private key authorized by that profile",
                        facts.hasMatchingAdHocIdentity),
                    Requirement(
                        "a trusted IPA and OTA manifest published on an HTTPS host",
                        facts.hasAdHocDeliveryReady),
                ])
        case .localOTAServer, .exportIPA, .ipswSignInstall, .liveContainerHost,
            .liveContainerIPAHandoff, .jitEnable, .refreshInstalled, .pairingFileImport,
            .directDeviceInstall:
            return RouteAssessment(
                route: route,
                availability: .notApplicable(
                    reason: "This route runs inside KagiStore, so it is not a first installation."),
                prerequisites: ["KagiStore already installed"])
        }
    }

    // MARK: - Judging

    /// A Mac-with-Xcode answer cannot override an explicit "no computer" answer.
    /// When the computer answer is unknown, the route remains undetermined rather
    /// than treating the Mac answer as proof that a computer is reachable now.
    private static func macWithXcodeFact(_ facts: DeviceFacts) -> Bool? {
        guard facts.hasMacWithXcode == true else { return facts.hasMacWithXcode }
        return facts.hasComputer
    }

    private struct Requirement {
        let label: String
        /// `nil` when the fact behind the label is unknown.
        let satisfied: Bool?

        init(_ label: String, _ satisfied: Bool?) {
            self.label = label
            self.satisfied = satisfied
        }
    }

    private static func judge(
        _ route: InstallationRouteID,
        _ requirements: [Requirement]
    ) -> RouteAssessment {
        let prerequisites = requirements.map(\.label)
        let missing = requirements.filter { $0.satisfied == false }.map(\.label)
        if !missing.isEmpty {
            return RouteAssessment(
                route: route,
                availability: .missingPrerequisites(missing),
                prerequisites: prerequisites)
        }
        let unknown = requirements.filter { $0.satisfied == nil }.map(\.label)
        if !unknown.isEmpty {
            return RouteAssessment(
                route: route,
                availability: .undetermined(unknown),
                prerequisites: prerequisites)
        }
        return RouteAssessment(
            route: route,
            availability: .available,
            prerequisites: prerequisites)
    }
}
