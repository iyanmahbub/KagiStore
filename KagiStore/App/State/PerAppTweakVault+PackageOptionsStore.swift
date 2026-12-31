//
//  PerAppTweakVault+PackageOptionsStore.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

@MainActor
extension PackageOptionsStore {
    private static let persistentTweakVault = PerAppTweakVault()
    private static let targetBundleDefaultsKey = "tweak-vault-target-bundle-identifier"

    var targetBundleIdentifier: String {
        get { UserDefaults.standard.string(forKey: Self.targetBundleDefaultsKey) ?? "" }
        set {
            UserDefaults.standard.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: Self.targetBundleDefaultsKey)
            objectWillChange.send()
        }
    }

    var persistentTweakEntries: [PerAppTweakVault.Entry] {
        Self.persistentTweakVault.entries(for: targetBundleIdentifier)
    }

    func addPersistentInjection(_ url: URL) -> String? {
        do {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            _ = try Self.persistentTweakVault.add(url, bundleIdentifier: targetBundleIdentifier)
            objectWillChange.send()
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    func setPersistentInjection(_ enabled: Bool, entryID: UUID) {
        do {
            try Self.persistentTweakVault.setEnabled(enabled, entryID: entryID, bundleIdentifier: targetBundleIdentifier)
            objectWillChange.send()
        } catch {
            // The UI refreshes from the manifest; an invalid transition is not applied.
        }
    }

    func removePersistentInjection(entryID: UUID) {
        do {
            try Self.persistentTweakVault.remove(entryID: entryID, bundleIdentifier: targetBundleIdentifier)
            objectWillChange.send()
        } catch {
            // Keep the manifest entry if durable removal could not be committed.
        }
    }

    func injections(forBundleIdentifier bundleIdentifier: String) -> [URL] {
        guard !bundleIdentifier.isEmpty else { return [] }
        return injections + Self.persistentTweakVault.verifiedPayloads(for: bundleIdentifier)
    }

    /// Dependency findings for the currently enabled, integrity-verified .deb
    /// payloads. No network lookup or package installation is performed.
    var persistentDebDependencyReview: DebDependencyResolver.Result? {
        let packages = Self.persistentTweakVault
            .verifiedPayloads(for: targetBundleIdentifier)
            .filter { $0.pathExtension.lowercased() == "deb" }
            .compactMap { url -> DebPackageMetadata? in
                guard let data = try? Data(contentsOf: url, options: [.mappedIfSafe]),
                    let metadata = try? DebPackageMetadata.read(from: data)
                else { return nil }
                return metadata
            }
        guard !packages.isEmpty else { return nil }
        return DebDependencyResolver.resolve(packages)
    }
}
