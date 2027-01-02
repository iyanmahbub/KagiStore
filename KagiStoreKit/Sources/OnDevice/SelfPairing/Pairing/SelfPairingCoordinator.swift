//
//  SelfPairingCoordinator.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Ordered steps of computer-free pairing. Each step must complete
/// before the next begins; the coordinator records progress and
/// refuses to skip.
public struct SelfPairingCoordinator: Sendable, Equatable {
    public enum Step: String, Codable, CaseIterable, Sendable {
        case identify
        case exchange
        case verify
        case persist
    }

    public enum PairingFlowError: Error, Equatable {
        case outOfOrder(Step)
    }

    private var completed: [Step] = []

    public init() {}

    public var currentStep: Step? {
        Step.allCases.first { !completed.contains($0) }
    }

    public var isFinished: Bool {
        currentStep == nil
    }

    /// Marks `step` done when it is exactly the next expected step.
    public mutating func complete(_ step: Step) throws {
        guard step == currentStep else {
            throw PairingFlowError.outOfOrder(step)
        }
        completed.append(step)
    }
}
