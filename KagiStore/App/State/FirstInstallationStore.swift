//
//  FirstInstallationStore.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Combine
import Foundation
import KagiStoreKit

/// Keeps the first-installation verdict current.
///
/// Every fact this store reports is either read from something KagiStore holds — imported
/// identities, profiles, pairing records, the stored account session — or answered by the
/// user. Nothing is inferred from the absence of an error, and nothing unmeasurable is
/// filled in as available: computer platform, Developer Mode, Apple ID availability, membership tier,
/// existing signer presence, a trusted IPA, and Ad Hoc device-profile coverage are asked or verified explicitly.
@MainActor
final class FirstInstallationStore: ObservableObject {
    @Published private(set) var facts: DeviceFacts
    @Published private(set) var outcome: FirstInstallationOutcome
    @Published private(set) var refreshedAt: Date?
    /// What each handoff route would do with the package the user selected.
    @Published private(set) var handoffVerdicts: [InstallationRouteID: InstallMethodVerdict] = [:]
    /// The package the route list was last judged against, if any.
    @Published private(set) var plannedPackage: InstallMethodPackage?
    /// One assessment per route, from the shared engine.
    @Published private(set) var unifiedAssessments: [UnifiedRouteAssessment] = []
    /// The plan for the current package, or the reason there is none.
    @Published private(set) var unifiedPlan: Result<InstallPlan, InstallPlanningRefusal>?

    /// The routes that can hand a package to another app in this build. They are concrete
    /// adapters from the kit, so the screen cannot invent a route the app cannot take.
    let installMethods: [any InstallMethodAdapter]

    /// The user's answers, persisted so the screen does not ask again on every launch.
    /// `nil` in the defaults means the user has not said.
    enum Answer: String, CaseIterable, Identifiable {
        case yes
        case no
        case unknown

        var id: String { rawValue }

        var title: String {
            switch self {
            case .yes: "Yes"
            case .no: "No"
            case .unknown: "Not sure"
            }
        }

        var boolValue: Bool? {
            switch self {
            case .yes: true
            case .no: false
            case .unknown: nil
            }
        }

        init(_ value: Bool?) {
            switch value {
            case true?: self = .yes
            case false?: self = .no
            case nil: self = .unknown
            }
        }
    }

    static let computerAnswerKey = "first-installation.computer-available"
    static let macXcodeAnswerKey = "first-installation.mac-with-xcode"
    static let developerModeAnswerKey = "first-installation.developer-mode"
    static let signerAnswerKey = "first-installation.signer-installed"
    static let packageAnswerKey = "first-installation.kagistore-ipa-ready"
    static let testFlightBuildAnswerKey = "first-installation.testflight-build-ready"
    static let appleIDAnswerKey = "first-installation.apple-id-available"
    static let paidMembershipAnswerKey = "first-installation.paid-membership"
    static let adHocProfileAnswerKey = "first-installation.adhoc-profile-includes-device"
    static let adHocDeliveryAnswerKey = "first-installation.adhoc-https-delivery-ready"

    private let signing: SigningStore
    private let pairing: PairingStore
    private let defaults: UserDefaults
    private var cancellables: Set<AnyCancellable> = []

    init(
        signing: SigningStore,
        pairing: PairingStore,
        defaults: UserDefaults = .standard,
        installMethods: [any InstallMethodAdapter] = PackageHandoffAdapter.standard
    ) {
        self.signing = signing
        self.pairing = pairing
        self.defaults = defaults
        self.installMethods = installMethods
        let initial = Self.assembleFacts(signing: signing, pairing: pairing, defaults: defaults)
        self.facts = initial
        self.outcome = FirstInstallationEvaluator.assess(initial)
        observeSources()
    }

    /// Re-reads every fact and re-judges every route. Called on appear, when the app's own
    /// stores change, and when the user answers a question.
    func refresh() {
        let updated = Self.assembleFacts(signing: signing, pairing: pairing, defaults: defaults)
        facts = updated
        outcome = FirstInstallationEvaluator.assess(updated)
        refreshedAt = Date()
    }

    /// Judges every handoff route against one measured package. A package is only offered
    /// to another app while every route that sends it agrees — and none of these verdicts
    /// say the package is installed, because a handoff is not an installation.
    /// One plan for one package, built from the routes this store holds.
    ///
    /// The store does not second-guess the engine: discovery, ordering and the
    /// fallback set come from the same code the app and its tests share, so a
    /// screen cannot drift into offering a route the engine would refuse.
    /// Recomputes the route list for a package and keeps it for the views.
    ///
    /// The app never re-derives a verdict: discovery, ordering and the fallback
    /// set come from the engine, so what a card shows and what the engine would
    /// do cannot disagree.
    func discoverRoutes(for package: InstallMethodPackage?) {
        plannedPackage = package
        guard let package else {
            unifiedAssessments = []
            unifiedPlan = nil
            return
        }
        let engine = UnifiedInstallEngine(adapters: installMethods, facts: facts)
        unifiedAssessments = engine.discover(package)
        unifiedPlan = engine.plan(package)
    }

    func unifiedPlan(
        for package: InstallMethodPackage,
        facts: DeviceFacts,
        preferring environment: InstallEnvironment? = nil
    ) -> Result<InstallPlan, InstallPlanningRefusal> {
        UnifiedInstallEngine(adapters: installMethods, facts: facts)
            .plan(package, preferring: environment)
    }

    func assessHandoff(for package: InstallMethodPackage?) {
        guard let package else {
            handoffVerdicts = [:]
            return
        }
        var verdicts: [InstallationRouteID: InstallMethodVerdict] = [:]
        for method in installMethods where method.handoff.sendsPackage {
            verdicts[method.route] = method.assess(package, facts: facts)
        }
        handoffVerdicts = verdicts
    }

    func answer(for question: Question) -> Answer {
        if case .appleIDAvailable = question,
            defaults.object(forKey: Self.appleIDAnswerKey) == nil,
            !signing.accounts.isEmpty
        {
            return .yes
        }
        return Answer(value(for: question))
    }

    func setAnswer(_ answer: Answer, for question: Question) {
        switch answer {
        case .yes: defaults.set(true, forKey: key(for: question))
        case .no: defaults.set(false, forKey: key(for: question))
        case .unknown: defaults.removeObject(forKey: key(for: question))
        }
        refresh()
    }

    enum Question: String, CaseIterable, Identifiable {
        case computerAvailable
        case macWithXcode
        case developerMode
        case signerInstalled
        case packageAvailable
        case testFlightBuildReady
        case appleIDAvailable
        case paidMembership
        case adHocProfileReady
        case adHocDeliveryReady

        var id: String { rawValue }

        var prompt: String {
            switch self {
            case .computerAvailable:
                "Can you use a computer now, with a cable for this iPhone?"
            case .macWithXcode:
                "If you have a computer, is it a Mac with Xcode installed?"
            case .developerMode:
                "Is Developer Mode enabled on this iPhone?"
            case .signerInstalled:
                "Is a signing app (a sideloader holding your Apple ID) already on this iPhone?"
            case .packageAvailable:
                "Do you already have a trusted KagiStore IPA file ready to open in that app?"
            case .testFlightBuildReady:
                "Is a processed KagiStore build already available for TestFlight in App Store Connect?"
            case .appleIDAvailable:
                "Do you have an Apple ID you can use for signing?"
            case .paidMembership:
                "Is that Apple ID enrolled in the paid Apple Developer Program?"
            case .adHocProfileReady:
                "Does the imported Ad Hoc profile include this iPhone's UDID and the KagiStore bundle ID?"
            case .adHocDeliveryReady:
                "Are the trusted KagiStore IPA and its OTA manifest published on an HTTPS host?"
            }
        }

        var detail: String {
            switch self {
            case .computerAvailable:
                "Not detectable: an iPhone cannot see whether a computer is nearby."
            case .macWithXcode:
                "Not detectable from the iPhone. Xcode development and TestFlight uploads need a Mac; Ad Hoc preparation can use other desktop platforms."
            case .developerMode:
                "Xcode development-signed builds require Developer Mode. TestFlight and Ad Hoc distribution do not."
            case .signerInstalled:
                "Not detectable: other apps are sandboxed, and asking iOS to open another app's scheme would need a declared allow-list and a cooperating app."
            case .packageAvailable:
                "The current release registry has no verified IPA artifact. Answer yes only if you already have a trusted KagiStore IPA from a source you control."
            case .testFlightBuildReady:
                "Not detectable from this iPhone. Answer yes only after App Store Connect has processed the uploaded build and it is available to distribute through TestFlight."
            case .appleIDAvailable:
                "An Apple ID used in another app or on a computer is not necessarily signed in to KagiStore."
            case .paidMembership:
                "A signed-in Apple ID does not prove paid membership; the tier is answered explicitly, not inferred."
            case .adHocProfileReady:
                "KagiStore verifies the profile signature, Ad Hoc distribution type, bundle ID and matching Apple Distribution identity. It cannot infer this iPhone's UDID without a device transport; check the device list before answering yes."
            case .adHocDeliveryReady:
                "Not inferred from a local file. Answer yes only after the trusted IPA and manifest are both reachable over HTTPS and the manifest points to that exact IPA."
            }
        }
    }

    // MARK: - Facts

    private func value(for question: Question) -> Bool? {
        let stored = key(for: question)
        guard defaults.object(forKey: stored) != nil else { return nil }
        return defaults.bool(forKey: stored)
    }

    private func key(for question: Question) -> String {
        switch question {
        case .computerAvailable: Self.computerAnswerKey
        case .macWithXcode: Self.macXcodeAnswerKey
        case .developerMode: Self.developerModeAnswerKey
        case .signerInstalled: Self.signerAnswerKey
        case .packageAvailable: Self.packageAnswerKey
        case .testFlightBuildReady: Self.testFlightBuildAnswerKey
        case .appleIDAvailable: Self.appleIDAnswerKey
        case .paidMembership: Self.paidMembershipAnswerKey
        case .adHocProfileReady: Self.adHocProfileAnswerKey
        case .adHocDeliveryReady: Self.adHocDeliveryAnswerKey
        }
    }

    private static func assembleFacts(
        signing: SigningStore,
        pairing: PairingStore,
        defaults: UserDefaults
    ) -> DeviceFacts {
        let version = ProcessInfo.processInfo.operatingSystemVersion.majorVersion
        let computer =
            defaults.object(forKey: computerAnswerKey) == nil
            ? nil
            : defaults.bool(forKey: computerAnswerKey)
        let macWithXcode =
            defaults.object(forKey: macXcodeAnswerKey) == nil
            ? nil
            : defaults.bool(forKey: macXcodeAnswerKey)
        let signer =
            defaults.object(forKey: signerAnswerKey) == nil
            ? nil
            : defaults.bool(forKey: signerAnswerKey)
        let appleID: Bool? =
            defaults.object(forKey: appleIDAnswerKey) == nil
            ? (signing.accounts.isEmpty ? nil : true)
            : defaults.bool(forKey: appleIDAnswerKey)
        let paidMembership: Bool? =
            defaults.object(forKey: paidMembershipAnswerKey) == nil
            ? nil
            : defaults.bool(forKey: paidMembershipAnswerKey)

        let account: DeviceFacts.AccountKind?
        if appleID == false {
            account = .none
        } else if appleID == true, paidMembership == true {
            account = .paid
        } else if appleID == true, paidMembership == false {
            account = .free
        } else {
            account = nil
        }

        let profileDeviceConfirmed: Bool? =
            defaults.object(forKey: adHocProfileAnswerKey) == nil
            ? nil
            : defaults.bool(forKey: adHocProfileAnswerKey)
        let eligibleAdHocProfiles = signing.profiles.filter { profile in
            let platforms = profile.entitlements["platforms"] as? [String]
            return profile.isValid()
                && profile.covers(bundleIdentifier: "app.kagistore.ios")
                && profile.entitlements["get-task-allow"] as? Bool == false
                && profile.provisionsAllDevices == false
                && profile.provisionedDevices?.isEmpty == false
                && (platforms == nil
                    || platforms?.contains(where: {
                        $0.caseInsensitiveCompare("iOS") == .orderedSame
                    }) == true)
        }
        let matchingDistributionIdentity = eligibleAdHocProfiles.contains { profile in
            signing.identities.contains { identity in
                guard identity.certificateKeyMatchVerified,
                    case .available = identity.signingKeyStatus,
                    (identity.commonName?.hasPrefix("Apple Distribution:") == true
                        || identity.commonName?.hasPrefix("iPhone Distribution:") == true),
                    let notBefore = identity.notBefore,
                    let notAfter = identity.notAfter,
                    notBefore <= Date(), notAfter > Date(),
                    let team = identity.teamIdentifier,
                    profile.matches(teamIdentifier: team),
                    profile.developerCertificates.contains(identity.certificateDER)
                else { return false }
                return signing.revocation[identity.stableReference]?
                    .isFreshVerifiedRevoked(for: identity.certificateDER) != true
            }
        }
        let matchingProfile = eligibleAdHocProfiles.isEmpty ? false : profileDeviceConfirmed

        let adHocDelivery: Bool? =
            defaults.object(forKey: adHocDeliveryAnswerKey) == nil
            ? nil
            : defaults.bool(forKey: adHocDeliveryAnswerKey)

        return DeviceFacts(
            iosMajorVersion: version,
            hasComputer: computer,
            hasMacWithXcode: computer == false ? false : macWithXcode,
            hasAppleID: appleID,
            hasDeveloperMode: defaults.object(forKey: developerModeAnswerKey) == nil
                ? nil
                : defaults.bool(forKey: developerModeAnswerKey),
            account: account,
            hasExistingSignerApp: signer,
            hasInstallablePackage: defaults.object(forKey: packageAnswerKey) == nil
                ? nil
                : defaults.bool(forKey: packageAnswerKey),
            hasTestFlightBuildReady: defaults.object(forKey: testFlightBuildAnswerKey) == nil
                ? nil
                : defaults.bool(forKey: testFlightBuildAnswerKey),
            hasSigningIdentity: !signing.identities.isEmpty,
            hasMatchingProfile: matchingProfile,
            hasMatchingAdHocIdentity: eligibleAdHocProfiles.isEmpty ? false : matchingDistributionIdentity,
            hasAdHocDeliveryReady: adHocDelivery,
            hasPairingRecord: !pairing.records.isEmpty,
            // A transport is established per installation attempt, so no static fact here
            // claims one exists.
            hasDeviceTransport: nil)
    }

    // MARK: - Reassessment

    private func observeSources() {
        // Reassessment is driven by the stores that hold the facts, so importing a
        // certificate or a pairing record changes the verdict without the user reloading
        // the screen.
        // Each source gets its own subscription rather than a merge that would need
        // unrelated store publishers to agree on one element type.
        signing.$identities
            .dropFirst()
            .sink { [weak self] _ in self?.refresh() }
            .store(in: &cancellables)
        signing.$profiles
            .dropFirst()
            .sink { [weak self] _ in self?.refresh() }
            .store(in: &cancellables)
        signing.$accounts
            .dropFirst()
            .sink { [weak self] _ in self?.refresh() }
            .store(in: &cancellables)
        signing.$revocation
            .dropFirst()
            .sink { [weak self] _ in self?.refresh() }
            .store(in: &cancellables)
        pairing.$records
            .dropFirst()
            .sink { [weak self] _ in self?.refresh() }
            .store(in: &cancellables)
    }
}
