//
//  UnifiedInstallEngine.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Where the work of installing happens, from the user's side of the screen.
///
/// This is the only environment vocabulary the app shows. A route belongs to one
/// of these; the user never picks a tool, they pick what they have.
public enum InstallEnvironment: String, Codable, Sendable, Hashable, CaseIterable {
    /// Nothing outside this device is involved.
    case computerless
    /// One setup step happens elsewhere; everything after that is here.
    case computerAssisted
    /// The work stays on a computer and the device is the destination.
    case computerBased

    /// Preference order used when several routes would work.
    public var rank: Int {
        switch self {
        case .computerless: return 0
        case .computerAssisted: return 1
        case .computerBased: return 2
        }
    }

    public var title: String {
        switch self {
        case .computerless: return "No computer"
        case .computerAssisted: return "One computer step"
        case .computerBased: return "With a computer"
        }
    }
}

/// The stages every installation passes through, whatever route carries it.
///
/// Naming them once is what makes the routes comparable: a route that cannot
/// reach `verification` is not a route that installs, and a route that needs
/// `pairing` on a computer says so at that stage rather than in a footnote.
public enum InstallProviderStage: String, Codable, Sendable, Hashable, CaseIterable {
    case bootstrap
    case pairing
    case transport
    case authentication
    case signing
    case installation
    case verification
    case recovery

    public var title: String {
        switch self {
        case .bootstrap: return "Getting the installer onto the device"
        case .pairing: return "Pairing this device"
        case .transport: return "Reaching the device"
        case .authentication: return "Signing in to Apple"
        case .signing: return "Signing the package"
        case .installation: return "Installing"
        case .verification: return "Verifying the result"
        case .recovery: return "Recovering from a failure"
        }
    }
}

/// What one stage can do here.
public enum InstallProviderAvailability: String, Codable, Sendable, Hashable, CaseIterable {
    /// This app performs the stage on the device.
    case onDevice
    /// One step on a computer, then never again for this device.
    case computerOnce
    /// Every use needs the computer present.
    case computerAlways
    /// Nothing available can perform this stage.
    case unavailable

    public var isPerformed: Bool { self != .unavailable }
}

/// One stage, supplied by whatever actually implements it.
///
/// Providers are declared rather than guessed: a stage with no provider is
/// `unavailable`, and an unavailable stage makes every route that needs it
/// ineligible instead of being quietly skipped.
public protocol InstallProvider: Sendable {
    var stage: InstallProviderStage { get }
    var availability: InstallProviderAvailability { get }
    /// What implements this stage, in the user's terms.
    var detail: String { get }
}

/// A provider that states what it can do. Concrete, not a placeholder: the
/// capability it declares is the whole of its behaviour.
public struct DeclaredInstallProvider: InstallProvider {
    public let stage: InstallProviderStage
    public let availability: InstallProviderAvailability
    public let detail: String

    public init(
        stage: InstallProviderStage,
        availability: InstallProviderAvailability,
        detail: String
    ) {
        self.stage = stage
        self.availability = availability
        self.detail = detail
    }
}

/// What this build can do at each stage.
public struct InstallProviderSet: Sendable {
    public let providers: [any InstallProvider]

    public init(providers: [any InstallProvider]) {
        self.providers = providers
    }

    /// The stages this build ships. Bootstrap is the app itself; pairing is
    /// either in-app or a single imported record; transport is the documented
    /// handoff interfaces. Nothing claims a computer-free transport.
    public static var current: InstallProviderSet {
        InstallProviderSet(providers: [
            DeclaredInstallProvider(
                stage: .bootstrap, availability: .onDevice,
                detail: "KagiStore is already on the device."),
            DeclaredInstallProvider(
                stage: .pairing, availability: .computerOnce,
                detail: "A pairing record is made once on a computer, or paired in app "
                    + "where the device supports it."),
            DeclaredInstallProvider(
                stage: .transport, availability: .computerOnce,
                detail: "Direct device sessions need a configured transport; the handoff "
                    + "routes need none."),
            DeclaredInstallProvider(
                stage: .authentication, availability: .onDevice,
                detail: "Apple Account sign-in happens in the app."),
            DeclaredInstallProvider(
                stage: .signing, availability: .onDevice,
                detail: "Signing runs in the app with your certificate and profile."),
            DeclaredInstallProvider(
                stage: .installation, availability: .computerOnce,
                detail: "iOS installs the signed package; a handoff route hands it over."),
            DeclaredInstallProvider(
                stage: .verification, availability: .onDevice,
                detail: "KagiStore checks the package and, on a direct session, the result."),
            DeclaredInstallProvider(
                stage: .recovery, availability: .onDevice,
                detail: "Every failure names its cause and the next step."),
        ])
    }

    /// The weakest availability declared for a stage; `.unavailable` when none is.
    public func availability(for stage: InstallProviderStage) -> InstallProviderAvailability {
        let declared = providers.filter { $0.stage == stage }
        guard !declared.isEmpty else { return .unavailable }
        if declared.contains(where: { $0.availability == .computerAlways }) {
            return .computerAlways
        }
        if declared.contains(where: { $0.availability == .computerOnce }) {
            return .computerOnce
        }
        if declared.contains(where: { $0.availability == .onDevice }) {
            return .onDevice
        }
        return .unavailable
    }

    /// The environment this build's providers imply.
    public var environment: InstallEnvironment {
        let stages = InstallProviderStage.allCases
        if stages.contains(where: { availability(for: $0) == .computerAlways }) {
            return .computerBased
        }
        if stages.contains(where: { availability(for: $0) == .computerOnce }) {
            return .computerAssisted
        }
        return .computerless
    }

    public func detail(for stage: InstallProviderStage) -> String? {
        providers.first { $0.stage == stage }?.detail
    }

    public var declaredStages: [InstallProviderStage] {
        InstallProviderStage.allCases.filter { availability(for: $0).isPerformed }
    }
}

/// One route, judged against the device and the providers.
public struct UnifiedRouteAssessment: Sendable, Hashable, Identifiable {
    public enum Decision: Sendable, Hashable {
        /// Can act now.
        case ready
        /// Right for this situation, missing something named here.
        case needsSetup([String])
        /// A provider stage it needs does not exist in this build.
        case unsupported(stage: InstallProviderStage)
        /// The route itself said no, with a reason.
        case refused(String)
    }

    public let route: InstallationRouteID
    public let stage: InstallRouteStage
    public let environment: InstallEnvironment
    public let decision: Decision
    /// The next step when there is one; always present for anything not ready.
    public let remedy: String?

    public var id: String { "\(route.rawValue)|\(stage.rawValue)" }
    public var isReady: Bool { decision == .ready }

    public init(
        route: InstallationRouteID,
        stage: InstallRouteStage,
        environment: InstallEnvironment,
        decision: Decision,
        remedy: String?
    ) {
        self.route = route
        self.stage = stage
        self.environment = environment
        self.decision = decision
        self.remedy = remedy
    }
}

/// What the user is being offered, and what happens if it does not work.
public struct InstallPlan: Sendable {
    public let chosen: UnifiedRouteAssessment
    /// Routes that would also work, in the order they would be tried.
    public let fallbacks: [UnifiedRouteAssessment]
    public let environment: InstallEnvironment
    /// The stages this plan will run, in order.
    public let stages: [InstallProviderStage]
    /// Plain sentences for the screen, including anything the user must accept.
    public let notices: [String]

    public init(
        chosen: UnifiedRouteAssessment,
        fallbacks: [UnifiedRouteAssessment],
        environment: InstallEnvironment,
        stages: [InstallProviderStage],
        notices: [String]
    ) {
        self.chosen = chosen
        self.fallbacks = fallbacks
        self.environment = environment
        self.stages = stages
        self.notices = notices
    }
}

/// Why no plan could be produced.
public enum InstallPlanningRefusal: Error, Equatable, Sendable {
    /// The package has no measured digest, so nothing may hand it anywhere.
    case packageUnmeasured
    /// No route applies to this package at all.
    case noRouteApplicable
    /// Routes apply, but each is missing something; these are the reasons.
    case everyRouteBlocked([String])

    public var explanation: String {
        switch self {
        case .packageUnmeasured:
            return "This package has no measured SHA-256, so it is not offered to any route."
        case .noRouteApplicable:
            return "No route in this build applies to this package on this device."
        case .everyRouteBlocked(let reasons):
            return "Nothing can run yet: " + reasons.joined(separator: " ")
        }
    }
}

/// Chooses a route for one package, and reports state that stays true.
///
/// The engine owns three decisions and nothing else: which routes apply, which
/// one is chosen, and what the result means. It never runs a transfer and never
/// declares an installation — that remains the device's answer.
public struct UnifiedInstallEngine: Sendable {
    public let adapters: [any InstallMethodAdapter]
    public let providers: InstallProviderSet
    public let facts: DeviceFacts

    public init(
        adapters: [any InstallMethodAdapter],
        providers: InstallProviderSet = .current,
        facts: DeviceFacts
    ) {
        self.adapters = adapters
        self.providers = providers
        self.facts = facts
    }

    /// Every route the build has, judged against this package and device.
    public func discover(_ package: InstallMethodPackage) -> [UnifiedRouteAssessment] {
        adapters.map { adapter in
            let environment = Self.environment(
                for: adapter.handoff, providers: providers, facts: facts)
            // A stage this build cannot perform makes the route ineligible,
            // before the route's own opinion is asked for.
            if adapter.handoff.sendsPackage,
                providers.availability(for: .transport) == .unavailable,
                adapter.handoff.interface == .deviceTransport
            {
                return UnifiedRouteAssessment(
                    route: adapter.route, stage: adapter.stage, environment: environment,
                    decision: .unsupported(stage: .transport),
                    remedy: "This build ships no device transport. Export the package or use "
                        + "the OTA handoff instead.")
            }
            switch adapter.assess(package, facts: facts) {
            case .ready:
                return UnifiedRouteAssessment(
                    route: adapter.route, stage: adapter.stage, environment: environment,
                    decision: .ready, remedy: nil)
            case .missing(let items):
                return UnifiedRouteAssessment(
                    route: adapter.route, stage: adapter.stage, environment: environment,
                    decision: .needsSetup(items),
                    remedy: "Still needed: " + items.joined(separator: "; ") + ".")
            case .refused(let reason):
                return UnifiedRouteAssessment(
                    route: adapter.route, stage: adapter.stage, environment: environment,
                    decision: .refused(reason), remedy: nil)
            }
        }
        .sorted(by: Self.precedes)
    }

    /// The route to use, with the alternatives that would also work.
    public func plan(
        _ package: InstallMethodPackage,
        preferring environment: InstallEnvironment? = nil
    ) -> Result<InstallPlan, InstallPlanningRefusal> {
        guard let digest = package.sha256, !digest.trimmingCharacters(in: .whitespaces).isEmpty
        else { return .failure(.packageUnmeasured) }

        let assessments = discover(package)
        guard !assessments.isEmpty else { return .failure(.noRouteApplicable) }

        let ordered =
            environment.map { preferred in
                assessments.sorted { lhs, rhs in
                    if lhs.environment == preferred, rhs.environment != preferred { return true }
                    if rhs.environment == preferred, lhs.environment != preferred { return false }
                    return Self.precedes(lhs, rhs)
                }
            } ?? assessments

        guard let chosen = ordered.first(where: { $0.isReady }) else {
            let reasons = ordered.compactMap(\.remedy)
            return .failure(reasons.isEmpty ? .noRouteApplicable : .everyRouteBlocked(reasons))
        }

        // A fallback must be one this device can actually reach. When the user
        // has told us there is no computer, offering a computer-based route as
        // the next thing to try would be a refusal dressed as a plan.
        let fallbacks = ordered.filter { candidate in
            guard candidate.id != chosen.id else { return false }
            guard case .needsSetup = candidate.decision else { return false }
            if facts.hasComputer == false, candidate.environment == .computerBased { return false }
            return candidate.environment.rank >= chosen.environment.rank
        }

        var notices: [String] = [
            "This route runs \(chosen.environment.title.lowercased()) on this device.",
            "Signing happens before the package leaves KagiStore; nothing is installed until "
                + "iOS reports it.",
        ]
        if case .needsSetup(let items) = chosen.decision {
            notices.append("Still needed: " + items.joined(separator: "; ") + ".")
        }

        return .success(
            InstallPlan(
                chosen: chosen,
                fallbacks: fallbacks,
                environment: chosen.environment,
                stages: stages(for: chosen),
                notices: notices))
    }

    /// The stages a route will actually run, in order.
    public func stages(for assessment: UnifiedRouteAssessment) -> [InstallProviderStage] {
        var stages: [InstallProviderStage] = [.bootstrap, .signing, .verification]
        if assessment.environment == .computerAssisted
            || assessment.environment == .computerBased
        {
            stages.insert(.pairing, at: 1)
        }
        if providers.availability(for: .transport) != .unavailable,
            assessment.environment == .computerBased
        {
            stages.insert(.transport, at: stages.count - 1)
        }
        stages.append(.recovery)
        return stages
    }

    /// Which environment a route belongs to, from its interface and the facts.
    public static func environment(
        for handoff: InstallHandoffCapability,
        providers: InstallProviderSet,
        facts: DeviceFacts
    ) -> InstallEnvironment {
        switch handoff.interface {
        case .xcode, .appStoreConnect:
            return .computerBased
        case .pairingImport:
            return .computerAssisted
        case .deviceTransport, .localOTA:
            return facts.hasDeviceTransport == true ? .computerless : .computerBased
        case .shareSheet, .files, .otaLink, .liveContainer, .jit:
            return .computerless
        }
    }

    private static func precedes(_ lhs: UnifiedRouteAssessment, _ rhs: UnifiedRouteAssessment) -> Bool {
        if lhs.environment.rank != rhs.environment.rank {
            return lhs.environment.rank < rhs.environment.rank
        }
        if lhs.stage != rhs.stage { return lhs.stage == .first }
        return lhs.route.rawValue < rhs.route.rawValue
    }
}

/// Something that stopped an attempt, named by the stage it stopped at.
public enum InstallObstacle: Equatable, Sendable {
    case missingPairingRecord
    case expiredPairingRecord
    case transportUnavailable
    case authenticationRequired(step: String)
    case authenticationFailed(String)
    case twoFactorRejected
    case missingSigningIdentity
    case missingProfile
    case invalidSignature(String)
    case unsupportedCapability(String)
    case deviceDisconnected
    case installationRejected(String)
    case verificationFailed(String)
    case cancelled
    case timedOut(seconds: TimeInterval)

    /// The stage this obstacle belongs to.
    public var stage: InstallProviderStage {
        switch self {
        case .missingPairingRecord, .expiredPairingRecord: return .pairing
        case .transportUnavailable, .deviceDisconnected: return .transport
        case .authenticationRequired, .authenticationFailed, .twoFactorRejected:
            return .authentication
        case .missingSigningIdentity, .missingProfile, .invalidSignature: return .signing
        case .unsupportedCapability, .installationRejected: return .installation
        case .verificationFailed: return .verification
        case .cancelled, .timedOut: return .recovery
        }
    }

    /// A stable, non-secret name for journals, tests and logs.
    public var identifier: String {
        switch self {
        case .missingPairingRecord: return "missingPairingRecord"
        case .expiredPairingRecord: return "expiredPairingRecord"
        case .transportUnavailable: return "transportUnavailable"
        case .authenticationRequired: return "authenticationRequired"
        case .authenticationFailed: return "authenticationFailed"
        case .twoFactorRejected: return "twoFactorRejected"
        case .missingSigningIdentity: return "missingSigningIdentity"
        case .missingProfile: return "missingProfile"
        case .invalidSignature: return "invalidSignature"
        case .unsupportedCapability: return "unsupportedCapability"
        case .deviceDisconnected: return "deviceDisconnected"
        case .installationRejected: return "installationRejected"
        case .verificationFailed: return "verificationFailed"
        case .cancelled: return "cancelled"
        case .timedOut: return "timedOut"
        }
    }

    /// A short heading for a row or a section.
    public var title: String {
        switch self {
        case .missingPairingRecord: return "No pairing record"
        case .expiredPairingRecord: return "The pairing record expired"
        case .transportUnavailable: return "No usable transport"
        case .authenticationRequired: return "Sign-in needed"
        case .authenticationFailed: return "Sign-in was refused"
        case .twoFactorRejected: return "Verification code rejected"
        case .missingSigningIdentity: return "No signing certificate"
        case .missingProfile: return "No matching profile"
        case .invalidSignature: return "The signature did not verify"
        case .unsupportedCapability: return "Not supported by this build"
        case .deviceDisconnected: return "The device disconnected"
        case .installationRejected: return "The device refused the install"
        case .verificationFailed: return "The package did not verify"
        case .cancelled: return "Cancelled"
        case .timedOut: return "Timed out"
        }
    }

    /// The obstacles a plan can actually meet, given the stages it runs.
    ///
    /// A recovery section built from this lists what could go wrong on *this*
    /// route rather than every failure the app knows about, which is the
    /// difference between guidance and a manual.
    public static func obstacles(for stages: [InstallProviderStage]) -> [InstallObstacle] {
        let reachable = Set(stages)
        let all: [InstallObstacle] = [
            .missingPairingRecord,
            .expiredPairingRecord,
            .transportUnavailable,
            .authenticationRequired(step: "the session ended while signing in"),
            .authenticationFailed("the sign-in was refused"),
            .twoFactorRejected,
            .missingSigningIdentity,
            .missingProfile,
            .invalidSignature("the signature did not verify after signing"),
            .deviceDisconnected,
            .installationRejected("the device refused the installation"),
            .verificationFailed("the package did not verify"),
            .cancelled,
            .timedOut(seconds: 120),
        ]
        return all.filter { reachable.contains($0.stage) }
    }

    /// What to do next. Never a retry that would hide the cause.
    public var nextSteps: [String] {
        switch self {
        case .missingPairingRecord:
            return [
                "Import a pairing record made on a computer, or pair this device in app "
                    + "where it is supported."
            ]
        case .expiredPairingRecord:
            return [
                "This pairing record has expired. Import a fresh one; the old one is kept "
                    + "until the new one is accepted."
            ]
        case .transportUnavailable:
            return [
                "No transport is configured. Export the signed package instead, or use the "
                    + "OTA handoff."
            ]
        case .authenticationRequired(let step):
            return ["Sign in again to continue: " + step + "."]
        case .authenticationFailed(let detail):
            return [
                "The sign-in was refused: " + detail + ". Check the account, then sign "
                    + "in again."
            ]
        case .twoFactorRejected:
            return [
                "The verification code was rejected. Request a new one from a device "
                    + "signed in to this Apple Account."
            ]
        case .missingSigningIdentity:
            return ["Import a certificate, or create one with your Apple Account."]
        case .missingProfile:
            return ["Choose a provisioning profile that covers this bundle identifier."]
        case .invalidSignature(let detail):
            return [
                "The signature did not verify: " + detail + ". Re-sign before handing the "
                    + "package on."
            ]
        case .unsupportedCapability(let detail):
            return ["This build cannot perform that step: " + detail + "."]
        case .deviceDisconnected:
            return [
                "The device stopped answering. Reconnect it, then check whether the app "
                    + "is already listed before trying again."
            ]
        case .installationRejected(let detail):
            return [
                "The device refused the installation: " + detail + ". Check the device's "
                    + "app list, then correct the profile or the package before another attempt."
            ]
        case .verificationFailed(let detail):
            return [
                "The package did not verify: " + detail + ". Nothing may be installed "
                    + "from it until it verifies."
            ]
        case .cancelled:
            return ["Cancelled. Nothing was transferred, signed or installed."]
        case .timedOut(let seconds):
            return ["Gave up after \(Int(seconds))s. Check the connection and try again."]
        }
    }
}

/// The evidence an installation claim is allowed to rest on.
public enum InstallEvidence: Equatable, Sendable {
    /// Nothing happened yet.
    case none
    /// A signed package exists on disk.
    case prepared(URL)
    /// A package was handed to another app or to iOS.
    case handedOff(InstallHandoffInterface)
    /// InstallationProxy completed, but a listing has not yet confirmed app identity and version.
    case installationProxyCompleted(deviceUDID: String, sha256: String)
    /// The device reported the app present, with this identity.
    case deviceReported(bundleIdentifier: String, version: String)
}

/// What the screen may say, and what it must not.
public struct InstallStateReport: Equatable, Sendable {
    public enum State: String, Equatable, Sendable {
        case planned
        case prepared
        case awaitingDeviceEvidence
        case installed
    }

    public let state: State
    public let detail: String
    /// True only when the device itself reported the app.
    public let isInstalled: Bool
}

extension InstallEvidence {
    /// The one place that decides whether anything may be called installed.
    public var report: InstallStateReport {
        switch self {
        case .none:
            return InstallStateReport(
                state: .planned, detail: "Nothing has been prepared yet.", isInstalled: false)
        case .prepared(let url):
            return InstallStateReport(
                state: .prepared,
                detail: "Signed package ready at \(url.lastPathComponent). It is not installed.",
                isInstalled: false)
        case .installationProxyCompleted(let deviceUDID, let sha256):
            return InstallStateReport(
                state: .awaitingDeviceEvidence,
                detail:
                    "InstallationProxy completed on \(deviceUDID) for package \(sha256.prefix(12)); waiting for a device listing to confirm the app and version.",
                isInstalled: false)
        case .handedOff(let interface):
            return InstallStateReport(
                state: .awaitingDeviceEvidence,
                detail: "Handed over through \(interface.rawValue). Handing a package to another "
                    + "app is not an installation; iOS has not reported the app as present.",
                isInstalled: false)
        case .deviceReported(let bundleIdentifier, let version):
            return InstallStateReport(
                state: .installed,
                detail: "The device reports \(bundleIdentifier) \(version) as present.",
                isInstalled: true)
        }
    }
}
