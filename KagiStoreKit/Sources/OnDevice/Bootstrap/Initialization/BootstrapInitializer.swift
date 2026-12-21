//
//  BootstrapInitializer.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Plans the remaining bootstrap steps from the current lifecycle
/// state. Execution belongs to the bootstrap runner; this type only
/// answers "what comes next" using the same transition table.
public struct BootstrapInitializer: Sendable {
    public init() {}

    /// The step to run from `state`, or nil when the bootstrap is
    /// already through its happy path or parked in a terminal move.
    public func nextStep(from state: BootstrapState) -> BootstrapState? {
        BootstrapState.happyPath
            .dropFirst()
            .first { state.canTransition(to: $0) }
    }

    /// Every step still ahead on a fresh device.
    public func remainingSteps(from state: BootstrapState) -> [BootstrapState] {
        guard let index = BootstrapState.happyPath.firstIndex(of: state) else {
            return []
        }
        return Array(BootstrapState.happyPath.dropFirst(index + 1))
    }
}
