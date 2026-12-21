//
//  BootstrapState.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Lifecycle of the on-device bootstrap — the computer-free path's
/// own state machine, distinct from the shared install pipeline.
///
/// A bootstrap runs `install → initialize → validate` before the
/// device is usable; `update`, `recover`, and `remove` are the
/// maintenance moves from a healthy or degraded state. Every
/// transition is explicit so persistence can resume mid-lifecycle
/// instead of restarting it.
public enum BootstrapState: String, Codable, Sendable, Hashable, CaseIterable {
    /// Installing the bootstrap package onto the device.
    case install
    /// First-run initialization of services and stores.
    case initialize
    /// Verifying the installation before declaring readiness.
    case validate
    /// Applying an update to an existing bootstrap.
    case update
    /// Repairing a degraded bootstrap from its last checkpoint.
    case recover
    /// Removing the bootstrap from the device.
    case remove

    /// The healthy path a fresh device walks, in order.
    public static let happyPath: [BootstrapState] = [
        .install, .initialize, .validate,
    ]

    /// Whether `self → next` is a legal lifecycle transition.
    public func canTransition(to next: BootstrapState) -> Bool {
        switch (self, next) {
        case (.install, .initialize),
            (.initialize, .validate),
            (.validate, .update), (.validate, .remove),
            (.update, .validate), (.update, .recover),
            (.recover, .validate), (.recover, .remove),
            (.validate, .recover):
            return true
        default:
            return false
        }
    }
}
