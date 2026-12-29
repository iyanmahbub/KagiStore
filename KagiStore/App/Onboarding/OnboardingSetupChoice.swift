//
//  OnboardingSetupChoice.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import KagiStoreKit

/// The supported setup choices, written the way a person chooses between them.
/// Automatic self-pairing remains reserved until its live transport is integrated.
///
/// `OnboardingPathPlan` still decides what this phone can do — that answer comes
/// from the system version and cannot be changed by tapping. This type only says
/// which supported offers the plan allows, and which screen each one opens.
struct OnboardingSetupChoice: Identifiable, Equatable, Sendable {
    enum Kind: String, Sendable {
        /// Reserved for the future live self-pairing transport; not offered until it is wired.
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
    /// An unsupported on-device signing version is offered no local signing choices.
    /// The wizard shows the capability limit instead of a route that cannot complete.
    static func available(for plan: OnboardingPathPlan) -> [OnboardingSetupChoice] {
        guard plan.isSupported else { return [] }
        var choices: [OnboardingSetupChoice] = []
        choices.append(
            OnboardingSetupChoice(
                kind: .pairingFile,
                title: "Computer pairing file",
                explanation: "Import a pairing record for inspection. Live device transport is not connected, "
                    + "so the record does not enable device listing or installation in this build.",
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
        case .selfPairing: return .pairingFile
        case .pairingFileOrCertificate: return .pairingFile
        case .unsupported: return nil
        }
    }
}
