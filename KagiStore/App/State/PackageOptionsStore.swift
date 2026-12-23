//
//  PackageOptionsStore.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import SwiftUI
import KagiStoreKit

/// Package customization applied to installs: metadata edits, tweak
/// payloads, and app-group selection.
///
/// The edits are global — they ride along with the next install until
/// reset — while picked payload files live only for the session, since
/// file access has to be re-granted after a relaunch.
@MainActor
final class PackageOptionsStore: ObservableObject {
    @Published var options: PackageEditOptions {
        didSet { save() }
    }
    @Published var injectionOptions: InjectionOptions {
        didSet { save() }
    }
    @Published var selectedAppGroups: Set<String> {
        didSet { save() }
    }
    /// Payloads chosen this session, in pick order.
    @Published var injections: [URL] = []

    private static let defaultsKey = "package-options"

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.defaultsKey),
            let saved = try? JSONDecoder().decode(Saved.self, from: data)
        {
            options = saved.options ?? PackageEditOptions()
            injectionOptions = saved.injectionOptions ?? InjectionOptions()
            selectedAppGroups = saved.appGroups ?? []
        } else {
            options = PackageEditOptions()
            injectionOptions = InjectionOptions()
            selectedAppGroups = []
        }
    }

    private struct Saved: Codable {
        var options: PackageEditOptions?
        var injectionOptions: InjectionOptions?
        var appGroups: Set<String>?
    }

    private func save() {
        var persistedOptions = options
        // User-selected icon bytes are intentionally session-only; writing
        // image payloads into UserDefaults would retain large untrusted blobs.
        persistedOptions.iconPNG = nil
        let saved = Saved(
            options: persistedOptions,
            injectionOptions: injectionOptions,
            appGroups: selectedAppGroups)
        if let data = try? JSONEncoder().encode(saved) {
            UserDefaults.standard.set(data, forKey: Self.defaultsKey)
        }
    }

    /// The edits to hand the pipeline, or nil when nothing is configured.
    var installEdits: PackageEditOptions? {
        options.isEmpty ? nil : options
    }

    /// The app-group selection as the pipeline wants it.
    var installAppGroups: Set<String>? {
        selectedAppGroups.isEmpty ? nil : selectedAppGroups
    }

    /// True when an install would carry anything custom.
    var isCustomized: Bool {
        installEdits != nil || !injections.isEmpty || installAppGroups != nil
    }

    func addInjection(_ url: URL) {
        guard !injections.contains(url) else { return }
        injections.append(url)
    }

    func removeInjections(at offsets: IndexSet) {
        injections.remove(atOffsets: offsets)
    }

    /// Every app group any imported profile grants, for the picker.
    func grantedAppGroups(from profiles: [ProvisioningProfile]) -> [String] {
        var groups: Set<String> = []
        for profile in profiles {
            if let granted = profile.entitlements["com.apple.security.application-groups"] as? [String] {
                groups.formUnion(granted)
            }
        }
        return groups.sorted()
    }

    func reset() {
        options = PackageEditOptions()
        injectionOptions = InjectionOptions()
        selectedAppGroups = []
        injections = []
    }
}
