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
/// filled in as available: the two facts iOS cannot expose, "is there a computer" and "is a
/// signing app already installed", start as unknown and stay unknown until the user answers.
@MainActor
final class FirstInstallationStore: ObservableObject {
    @Published private(set) var facts: DeviceFacts
    @Published private(set) var outcome: FirstInstallationOutcome
    @Published private(set) var refreshedAt: Date?
    /// What each handoff route would do with the package the user selected.
    @Published private(set) var handoffVerdicts: [InstallationRouteID: InstallMethodVerdict] = [:]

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
    static let signerAnswerKey = "first-installation.signer-installed"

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
        Answer(value(for: question))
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
        case signerInstalled

        var id: String { rawValue }

        var prompt: String {
            switch self {
            case .computerAvailable:
                "Can you use a computer now, with a cable for this iPhone?"
            case .signerInstalled:
                "Is a signing app (a sideloader holding your Apple ID) already on this iPhone?"
            }
        }

        var detail: String {
            switch self {
            case .computerAvailable:
                "Not detectable: an iPhone cannot see whether a computer is nearby."
            case .signerInstalled:
                "Not detectable: other apps are sandboxed, and asking iOS to open another app's scheme would need a declared allow-list and a cooperating app."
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
        case .signerInstalled: Self.signerAnswerKey
        }
    }

    private static func assembleFacts(
        signing: SigningStore,
        pairing: PairingStore,
        defaults: UserDefaults
    ) -> DeviceFacts {
        let version = ProcessInfo.processInfo.operatingSystemVersion.majorVersion
        let computer = defaults.object(forKey: computerAnswerKey) == nil
            ? nil
            : defaults.bool(forKey: computerAnswerKey)
        let signer = defaults.object(forKey: signerAnswerKey) == nil
            ? nil
            : defaults.bool(forKey: signerAnswerKey)

        // An account session means an Apple ID is present, not that it is paid: the tier is
        // a developer-portal fact, so it stays unknown rather than being guessed.
        let account: DeviceFacts.AccountKind? = signing.accounts.isEmpty ? .none : nil

        return DeviceFacts(
            iosMajorVersion: version,
            hasComputer: computer,
            account: account,
            hasExistingSignerApp: signer,
            hasSigningIdentity: !signing.identities.isEmpty,
            hasMatchingProfile: !signing.profiles.isEmpty,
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
        signing.$identities
            .merge(with: signing.$profiles, signing.$accounts)
            .dropFirst()
            .sink { [weak self] _ in self?.refresh() }
            .store(in: &cancellables)
        pairing.$records
            .dropFirst()
            .sink { [weak self] _ in self?.refresh() }
            .store(in: &cancellables)
    }
}
