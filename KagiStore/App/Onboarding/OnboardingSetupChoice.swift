//
//  OnboardingSetupChoice.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import KagiStoreKit

/// The three ways a first install can start, written the way a person chooses
/// between them rather than the way the code branches.
///
/// `OnboardingPathPlan` still decides what this phone can do — that answer comes
/// from the system version and cannot be changed by tapping. This type only says
/// which of the three offers the plan allows, and which screen each one opens.
struct OnboardingSetupChoice: Identifiable, Equatable, Sendable {
    enum Kind: String, Sendable {
        /// iOS 27 and later: the device pairs with itself.
        case selfPairing
        /// iOS 17.4 to 26.x: one pairing record, created once on a computer.
        case pairingFile
        /// Any supported version: a `.p12` the user already owns.
        case certificate
    }

    let kind: Kind
    let title: String
    let explanation: String
    let leadsTo: OnboardingPathPlan.Step

    var id: String { kind.rawValue }

    /// The offers this plan allows, in the order a person should consider them.
    ///
    /// An unsupported version is offered nothing: the wizard shows the reason
    /// instead of a choice that cannot be completed. A handoff that already holds
    /// a certificate still shows all three — importing a second identity is a
    /// decision the user is allowed to make.
    static func available(for plan: OnboardingPathPlan) -> [OnboardingSetupChoice] {
        guard plan.isSupported else { return [] }
        var choices: [OnboardingSetupChoice] = []
        if plan.path == .selfPairing {
            choices.append(
                OnboardingSetupChoice(
                    kind: .selfPairing,
                    title: "No-PC self-pairing",
                    explanation: "Pair this iPhone with itself. No computer is needed at "
                        + "any point, and the six-digit code is the whole handshake.",
                    leadsTo: .selfPairing))
        }
        choices.append(
            OnboardingSetupChoice(
                kind: .pairingFile,
                title: "Computer pairing file",
                explanation: "Create one pairing record on a computer, import it once, "
                    + "and install from the phone from then on.",
                leadsTo: .pairingFile))
        choices.append(
            OnboardingSetupChoice(
                kind: .certificate,
                title: "Developer certificate (.p12)",
                explanation: "Already hold a signing certificate? Import the .p12 with its "
                    + "password and skip the Apple ID sign-in.",
                leadsTo: .certificateOnly))
        return choices
    }

    /// The offer the plan takes by default, so the wizard can mark it.
    static func recommended(for plan: OnboardingPathPlan) -> Kind? {
        switch plan.path {
        case .selfPairing: return .selfPairing
        case .pairingFileOrCertificate: return .pairingFile
        case .unsupported: return nil
        }
    }
}
