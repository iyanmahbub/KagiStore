// Copyright (c) KagiStore. All rights reserved.

import Foundation

/// Tracks only installs the paired-device tunnel confirmed with installation_proxy.
enum ConfirmedInstallationRegistry {
    static let storageKey = "confirmedInstalledBundleIdentifiers"

    static func contains(_ bundleIdentifier: String, in storedValue: String) -> Bool {
        identifiers(in: storedValue).contains(normalize(bundleIdentifier))
    }

    static func record(_ bundleIdentifier: String, defaults: UserDefaults = .standard) {
        let identifier = normalize(bundleIdentifier)
        guard !identifier.isEmpty else { return }
        var identifiers = identifiers(in: defaults.string(forKey: storageKey) ?? "")
        identifiers.insert(identifier)
        defaults.set(identifiers.sorted().joined(separator: "\n"), forKey: storageKey)
    }

    static func remove(_ bundleIdentifier: String, defaults: UserDefaults = .standard) {
        let identifier = normalize(bundleIdentifier)
        guard !identifier.isEmpty else { return }
        var identifiers = identifiers(in: defaults.string(forKey: storageKey) ?? "")
        identifiers.remove(identifier)
        defaults.set(identifiers.sorted().joined(separator: "\n"), forKey: storageKey)
    }

    private static func identifiers(in storedValue: String) -> Set<String> {
        Set(storedValue.split(separator: "\n").map { normalize(String($0)) }.filter { !$0.isEmpty })
    }

    private static func normalize(_ value: String) -> String {
        value.components(separatedBy: ".clone.").first?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            ?? value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}
