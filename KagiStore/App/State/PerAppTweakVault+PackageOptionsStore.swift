//
//  PerAppTweakVault+PackageOptionsStore.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import KagiStoreKit

struct PersistentDebDependencyReview: Sendable {
    let result: DebDependencyResolver.Result?
    let unreadablePackageNames: [String]
}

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

    /// Includes all payload bytes and per-app enabled/disabled assignments.
    /// The returned archive is intended to be stored only inside a sealed KagiVault.
    func exportPersistentTweakVaultArchive() throws -> Data {
        try Self.persistentTweakVault.exportPortableArchive()
    }

    func validatePersistentTweakVaultArchive(_ data: Data) throws {
        try Self.persistentTweakVault.validatePortableArchive(data)
    }

    func restorePersistentTweakVaultArchive(_ data: Data) throws {
        try Self.persistentTweakVault.restorePortableArchive(data)
        objectWillChange.send()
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
    func loadPersistentDebDependencyReview() async -> PersistentDebDependencyReview? {
        let urls = Self.persistentTweakVault
            .verifiedPayloads(for: targetBundleIdentifier)
            .filter { $0.pathExtension.lowercased() == "deb" }
        guard !urls.isEmpty else { return nil }
        return await Task.detached(priority: .utility) {
            var packages: [DebPackageMetadata] = []
            var unreadable: [String] = []
            for url in urls {
                guard let data = try? Data(contentsOf: url, options: [.mappedIfSafe]),
                    let metadata = try? DebPackageMetadata.read(from: data)
                else {
                    unreadable.append(url.lastPathComponent)
                    continue
                }
                packages.append(metadata)
            }
            return PersistentDebDependencyReview(
                result: packages.isEmpty ? nil : DebDependencyResolver.resolve(packages),
                unreadablePackageNames: unreadable.sorted())
        }.value
    }
}
