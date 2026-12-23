//
//  AppLifecycleCoordinator.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Records foreground activations and notifies subscribers once per
/// transition. Kept free of SwiftUI so the lifecycle logic is testable
/// without a scene.
final class AppLifecycleCoordinator {
    private let onActivate: () -> Void
    private(set) var activationCount = 0
    private var lastActivation: Date?

    init(onActivate: @escaping () -> Void = {}) {
        self.onActivate = onActivate
    }

    /// Called when the app becomes active. Repeated activations
    /// within `debounce` seconds are counted but do not re-notify.
    func activate(
        at date: Date = Date(),
        debounce: TimeInterval = 1
    ) {
        activationCount += 1
        if let last = lastActivation,
            date.timeIntervalSince(last) < debounce
        {
            return
        }
        lastActivation = date
        onActivate()
    }
}
