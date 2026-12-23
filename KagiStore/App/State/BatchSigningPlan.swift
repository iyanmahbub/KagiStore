//
//  BatchSigningPlan.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import KagiStoreKit

/// Immutable package-specific inputs captured during batch preparation.
/// Credential bytes are never carried in this plan; the strict install
/// pipeline resolves the fingerprint again immediately before signing.
struct BatchSigningPackage: Sendable, Identifiable {
    let id: UUID
    let sourceURL: URL
    let sourceSHA256: String
    let displayName: String
    let bundleIdentifier: String
    let extensionBundleIdentifiers: [String]
    let identityReference: String
    let profileAssignments: [String: String]
    let edits: PackageEditOptions?
    let injections: [URL]
    let injectionOptions: InjectionOptions
    let appGroups: Set<String>?
    let entitlementOverrides: EntitlementOverrides

    init(
        id: UUID = UUID(), sourceURL: URL, sourceSHA256: String,
        displayName: String, bundleIdentifier: String,
        extensionBundleIdentifiers: [String] = [], identityReference: String,
        profileAssignments: [String: String], edits: PackageEditOptions?,
        injections: [URL] = [], injectionOptions: InjectionOptions = InjectionOptions(),
        appGroups: Set<String>? = nil, entitlementOverrides: EntitlementOverrides = .empty
    ) {
        self.id = id
        self.sourceURL = sourceURL
        self.sourceSHA256 = sourceSHA256.lowercased()
        self.displayName = displayName
        self.bundleIdentifier = bundleIdentifier
        self.extensionBundleIdentifiers = extensionBundleIdentifiers
        self.identityReference = identityReference
        self.profileAssignments = profileAssignments
        self.edits = edits
        self.injections = injections
        self.injectionOptions = injectionOptions
        self.appGroups = appGroups
        self.entitlementOverrides = entitlementOverrides
    }

    static func applying(
        _ preset: PackageOptionsPreset, to sourceURL: URL, sourceSHA256: String,
        displayName: String, bundleIdentifier: String,
        extensionBundleIdentifiers: [String] = [], identityReference: String,
        profileAssignments: [String: String], injections: [URL] = []
    ) throws -> BatchSigningPackage {
        guard preset.isValid else {
            throw StoreError.preconditionFailed("This Package Option Preset is invalid or incomplete.")
        }
        let overrides: EntitlementOverrides
        if let data = preset.entitlementOverrides {
            overrides = try EntitlementOverrides(propertyListData: data)
        } else {
            overrides = .empty
        }
        return BatchSigningPackage(
            sourceURL: sourceURL,
            sourceSHA256: sourceSHA256,
            displayName: displayName,
            bundleIdentifier: bundleIdentifier,
            extensionBundleIdentifiers: extensionBundleIdentifiers,
            identityReference: identityReference,
            profileAssignments: profileAssignments,
            edits: preset.options.isEmpty ? nil : preset.options,
            injections: injections,
            injectionOptions: preset.injectionOptions,
            appGroups: preset.appGroups.isEmpty ? nil : preset.appGroups,
            entitlementOverrides: overrides)
    }

    var signingTargets: [String] {
        let main = edits?.resolvedBundleIdentifier(current: bundleIdentifier) ?? bundleIdentifier
        return [main] + (edits?.removePlugins == true ? [] : extensionBundleIdentifiers)
    }
}

enum BatchSigningPlanValidation {
    static let maximumPackages = 30

    static func errors(for packages: [BatchSigningPackage]) -> [String] {
        guard !packages.isEmpty else { return ["Select at least one IPA or TIPA package."] }
        guard packages.count <= maximumPackages else {
            return ["A signing batch can contain at most \(maximumPackages) packages."]
        }

        var errors: [String] = []
        var ids = Set<UUID>()
        for package in packages {
            let label = package.displayName.isEmpty ? package.sourceURL.lastPathComponent : package.displayName
            if !ids.insert(package.id).inserted {
                errors.append("\(label): this package appears more than once in the batch plan.")
            }
            guard package.sourceURL.isFileURL,
                ["ipa", "tipa"].contains(package.sourceURL.pathExtension.lowercased())
            else {
                errors.append("\(label): choose a local IPA or TIPA file.")
                continue
            }
            guard package.sourceSHA256.count == 64,
                package.sourceSHA256.allSatisfy({ $0.isHexDigit })
            else {
                errors.append("\(label): the inspected package digest is missing or invalid.")
                continue
            }
            guard !package.identityReference.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                errors.append("\(label): choose a signing identity explicitly.")
                continue
            }
            let targets = package.signingTargets
            if targets.contains(where: { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
                errors.append("\(label): the app or extension bundle identifier is empty.")
            }
            if Set(targets).count != targets.count {
                errors.append("\(label): bundle identifiers must be unique across the app and its extensions.")
            }
            let assignments = package.profileAssignments
            for target in targets {
                guard let uuid = assignments[target],
                    !uuid.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                else {
                    errors.append("\(label): choose a provisioning profile for \(target).")
                    continue
                }
            }
            if assignments.keys.contains(where: { !package.signingTargets.contains($0) }) {
                errors.append("\(label): one or more profile assignments do not match a package bundle target.")
            }
            do {
                _ = try package.entitlementOverrides.propertyListValues()
            } catch {
                errors.append("\(label): the entitlement request snapshot is invalid.")
            }
        }
        return errors
    }

}
