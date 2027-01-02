//
//  OnboardingPathPlan.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import KagiStoreKit

/// Which first-launch path this phone takes, decided before anything is shown.
///
/// The path is a capability boundary, not a claim that a transport is available.
/// iOS 27 exposes a remote-pairing service, but this build does not connect to it.
/// Earlier supported versions can import a pairing record or use a certificate-only
/// route. The plan keeps those limits consistent across the wizard and support pages.
struct OnboardingPathPlan: Equatable {
    /// How the app will reach the device for the first time.
    enum Path: String, Equatable, CaseIterable {
        /// iOS 27 and later: the system pairing service exists; the app transport is not wired yet.
        case selfPairing
        /// iOS 17.4–26: a pairing record import, or certificate-only HTTPS.
        case pairingFileOrCertificate
        /// Older than 17.4: the app runs, but its on-device signing setup is unavailable.
        case unsupported

        var title: String {
            switch self {
            case .selfPairing: return "Automatic pairing status"
            case .pairingFileOrCertificate: return "Pairing record or certificate"
            case .unsupported: return "On-device signing unavailable"
            }
        }

        var explanation: String {
            switch self {
            case .selfPairing:
                return
                    "This iOS version supports the system remote-pairing service, but the live "
                    + "pairing transport is not connected in this build yet. Use an imported "
                    + "pairing record or a certificate-only setup path for now."
            case .pairingFileOrCertificate:
                return
                    "This iOS version does not answer the system remote-pairing service. A pairing record "
                    + "can be imported and inspected, but the live device transport is not connected. "
                    + "Certificate-only signing remains available when its profile and identity are valid."
            case .unsupported:
                return
                    "KagiStore can run on this iOS version, but its on-device signing setup needs iOS "
                    + "17.4 or later. Use an external signer or computer-based route for installation."
            }
        }
    }

    /// How the user proves they may sign.
    enum AccountSetup: String, Equatable, CaseIterable {
        case appleID
        case certificate

        var title: String {
            switch self {
            case .appleID: return "Apple ID"
            case .certificate: return "Certificate (.p12)"
            }
        }

        var summary: String {
            switch self {
            case .appleID:
                return
                    "Sign in with an Apple ID and KagiStore asks Apple for a certificate and "
                    + "profile. Free accounts hold three apps for seven days."
            case .certificate:
                return
                    "Import a .p12 and its password. Nothing is sent to Apple, and the "
                    + "profile you already have decides the entitlements."
            }
        }
    }

    /// One screen of the wizard, in the order it is shown.
    enum Step: String, Equatable, CaseIterable {
        case welcome
        case devicePath
        case selfPairing
        case pairingFile
        case certificateOnly
        case transport
        case account
        case transferServer
        case finish

        var title: String {
            switch self {
            case .welcome: return "Welcome"
            case .devicePath: return "How this phone connects"
            case .selfPairing: return "Automatic pairing status"
            case .pairingFile: return "Import a pairing record"
            case .certificateOnly: return "Certificate-only mode"
            case .transport: return "Choose a transport"
            case .account: return "Sign in or import a certificate"
            case .transferServer: return "Wi-Fi file transfer"
            case .finish: return "Ready"
            }
        }
    }

    let path: Path
    let steps: [Step]

    /// The oldest iOS version supported by KagiStore's on-device signing setup.
    static let minimumOnDeviceSigningVersion: (major: Int, minor: Int) = (17, 4)
    /// The first version that answers the remote-pairing service itself.
    static let selfPairingVersion: (major: Int, minor: Int) = (27, 0)

    /// Builds the plan from a system version.
    init(iOSVersionMajor: Int, minor: Int) {
        if Self.atLeast(major: iOSVersionMajor, minor: minor, Self.selfPairingVersion) {
            path = .selfPairing
        } else if Self.atLeast(major: iOSVersionMajor, minor: minor, Self.minimumOnDeviceSigningVersion) {
            path = .pairingFileOrCertificate
        } else {
            path = .unsupported
        }
        steps = Self.steps(for: path)
    }

    static func atLeast(
        major: Int, minor: Int, _ floor: (major: Int, minor: Int)
    ) -> Bool {
        major != floor.major ? major > floor.major : minor >= floor.minor
    }

    /// The plan for the device this build is running on.
    static func current(systemVersion: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion)
        -> OnboardingPathPlan
    {
        OnboardingPathPlan(iOSVersionMajor: systemVersion.majorVersion, minor: systemVersion.minorVersion)
    }

    static func steps(for path: Path) -> [Step] {
        switch path {
        case .selfPairing:
            return [
                .welcome, .devicePath, .selfPairing, .pairingFile, .certificateOnly,
                .transport, .account, .transferServer, .finish,
            ]
        case .pairingFileOrCertificate:
            return [
                .welcome, .devicePath, .pairingFile, .certificateOnly, .transport, .account,
                .transferServer, .finish,
            ]
        case .unsupported:
            return [.welcome, .devicePath, .finish]
        }
    }

    var isSupported: Bool { path != .unsupported }

    var firstStep: Step { steps.first ?? .welcome }

    /// Restores an interrupted wizard only when the saved step belongs to the
    /// currently supported path. A stale step from another iOS route is ignored.
    func resumedStep(savedRawValue: String?, fallback: Step) -> Step {
        guard let savedRawValue,
            let saved = Step(rawValue: savedRawValue),
            steps.contains(saved)
        else { return fallback }
        return saved
    }

    /// The step after `step`, or `nil` at the end.
    func step(after step: Step) -> Step? {
        guard let index = steps.firstIndex(of: step), index + 1 < steps.count else { return nil }
        return steps[index + 1]
    }

    /// How many screens are done when `step` is showing, for a progress bar.
    func completedFraction(at step: Step) -> Double {
        guard let index = steps.firstIndex(of: step), !steps.isEmpty else { return 0 }
        return Double(index) / Double(steps.count)
    }

    /// The code window a self-pairing session shows, or `nil` when this path has
    /// no code to wait for.
    func codeCountdownText(_ presentation: PairingCodePresentation?) -> String? {
        guard path == .selfPairing else { return nil }
        guard let presentation else {
            return "Automatic self-pairing is not connected in this build. Import a pairing record instead."
        }
        return "\(presentation.countdown) left for the \(SelfPairingSession.codeLength)-digit code"
    }

    /// Which transport to try first, given what the phone can see.
    ///
    /// The wizard does not invent a route: it hands the evidence to
    /// `DeviceTransportRouter` and shows the ordered answer, including the
    /// reasons for the paths it will not use.
    func transportPlan(_ evidence: DeviceTransportRouter.Evidence) -> DeviceTransportRouter.Decision {
        DeviceTransportRouter.route(evidence)
    }

    /// A configuration file the wizard can export.
    struct LoopbackFile: Identifiable, Equatable {
        let name: String
        let text: String

        var id: String { name }
    }

    /// The loopback configuration this build can hand to a tunnel client.
    ///
    /// Both files describe the same bridge, so the wizard offers the flavour the
    /// user's client speaks and points at the file it expects.
    static func loopbackFiles() -> [LoopbackFile] {
        LoopbackProxy.Flavor.allCases.map { flavour in
            let proxy = LoopbackProxy.standard(flavour)
            return LoopbackFile(name: proxy.fileName, text: proxy.configurationText())
        }
    }

    /// The sentence shown when the device path cannot be completed.
    var blockedExplanation: String? {
        guard !isSupported else { return nil }
        return
            "KagiStore can run on this iOS version, but on-device signing needs iOS "
            + "\(Self.minimumOnDeviceSigningVersion.major)."
            + "\(Self.minimumOnDeviceSigningVersion.minor) or later. Use an external signer or computer-based route for signing."
    }
}
