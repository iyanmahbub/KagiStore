//
//  KagiEnvironmentInjection.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI

/// Hands every shared store to a presentation boundary explicitly.
///
/// SwiftUI copies the environment of the presenting view into a sheet, and for
/// a plain `View` that copy is reliable. The root shell is not plain: the five
/// tabs are UIKit hosting controllers inside a `UIViewControllerRepresentable`,
/// and a sheet raised from that shell is built in a new hosting controller of
/// its own. When the copy does not arrive, a screen that reads a store with
/// `@EnvironmentObject` does not degrade — it traps with "No ObservableObject
/// of type SigningStore found", which is a force close on the way to Profile.
///
/// Injecting the stores again at the boundary makes the question moot: the
/// sheet carries its own copy whether or not the inherited one survived. The
/// values are references to the same objects, so nothing is duplicated and no
/// second source of truth appears.
struct KagiEnvironmentInjection: ViewModifier {
    @EnvironmentObject private var environment: AppEnvironment
    @EnvironmentObject private var appearance: AppearanceStore

    func body(content: Content) -> some View {
        content
            .environmentObject(environment)
            .environmentObject(environment.sourceStore)
            .environmentObject(environment.libraryStore)
            .environmentObject(environment.libraryManagementStore)
            .environmentObject(environment.downloadStore)
            .environmentObject(environment.signingStore)
            .environmentObject(environment.firstInstallationStore)
            .environmentObject(environment.signerHandoffStore)
            .environmentObject(environment.settingsStore)
            .environmentObject(environment.pairingStore)
            .environmentObject(environment.packageOptionsStore)
            .environmentObject(appearance)
            .preferredColorScheme(appearance.effectiveColorScheme)
    }
}

extension View {
    /// Applies the full store set to a subtree — use it on the root of every
    /// sheet or cover that reads stores.
    func kagiEnvironment() -> some View {
        modifier(KagiEnvironmentInjection())
    }
}
