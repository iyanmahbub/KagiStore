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
    let extensionBundlePaths: [String: String]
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
        appGroups: Set<String>? = nil, entitlementOverrides: EntitlementOverrides = .empty,
        extensionBundlePaths: [String: String] = [:]
    ) {
        self.id = id
        self.sourceURL = sourceURL
        self.sourceSHA256 = sourceSHA256.lowercased()
        self.displayName = displayName
        self.bundleIdentifier = bundleIdentifier
        self.extensionBundleIdentifiers = extensionBundleIdentifiers
        self.extensionBundlePaths = extensionBundlePaths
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
        profileAssignments: [String: String], injections: [URL] = [],
        extensionBundlePaths: [String: String] = [:]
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
            entitlementOverrides: overrides,
            extensionBundlePaths: extensionBundlePaths)
    }

    func replacing(
        identityReference: String? = nil,
        profileAssignments: [String: String]? = nil,
        edits: PackageEditOptions? = nil,
        injections: [URL]? = nil,
        injectionOptions: InjectionOptions? = nil,
        appGroups: Set<String>? = nil,
        entitlementOverrides: EntitlementOverrides? = nil,
        extensionBundlePaths: [String: String]? = nil
    ) -> BatchSigningPackage {
        let resolvedGroups: Set<String>?
        if let appGroups { resolvedGroups = appGroups.isEmpty ? nil : appGroups }
        else { resolvedGroups = self.appGroups }
        return BatchSigningPackage(
            id: id,
            sourceURL: sourceURL,
            sourceSHA256: sourceSHA256,
            displayName: displayName,
            bundleIdentifier: bundleIdentifier,
            extensionBundleIdentifiers: extensionBundleIdentifiers,
            identityReference: identityReference ?? self.identityReference,
            profileAssignments: profileAssignments ?? self.profileAssignments,
            edits: edits ?? self.edits,
            injections: injections ?? self.injections,
            injectionOptions: injectionOptions ?? self.injectionOptions,
            appGroups: resolvedGroups,
            entitlementOverrides: entitlementOverrides ?? self.entitlementOverrides,
            extensionBundlePaths: extensionBundlePaths ?? self.extensionBundlePaths)
    }

    func matchesReviewedSourceDigest(_ actualSHA256: String) -> Bool {
        sourceSHA256.caseInsensitiveCompare(actualSHA256) == .orderedSame
    }

    func matchesStagedSource(
        sourceDigestBefore: String, sourceDigestAfter: String, stagedDigest: String
    ) -> Bool {
        matchesReviewedSourceDigest(sourceDigestBefore)
            && sourceDigestAfter.caseInsensitiveCompare(sourceDigestBefore) == .orderedSame
            && stagedDigest.caseInsensitiveCompare(sourceDigestBefore) == .orderedSame
    }

    func makeInstallRequest(
        stagedURL: URL, workspaceDirectory: URL, expectedSourceSHA256: String,
        stagedInjections: [URL], batchID: UUID, batchItemID: UUID,
        signingPresetID: UUID?, signingPresetName: String?,
        signingPolicy: SigningPolicySnapshot?, deviceUDID: String? = nil
    ) throws -> InstallRequest {
        InstallRequest(
            source: .local(stagedURL),
            channel: .export,
            identityReference: identityReference,
            entitlementOverrides: try entitlementOverrides.propertyListValues(),
            workspaceDirectory: workspaceDirectory,
            deviceUDID: deviceUDID,
            edits: edits,
            injections: stagedInjections,
            injectionOptions: injectionOptions,
            appGroups: appGroups,
            signingPresetID: signingPresetID,
            signingPresetName: signingPresetName,
            displayNameOverride: displayName,
            signingBatchID: batchID,
            signingBatchItemID: batchItemID,
            signingPolicy: signingPolicy,
            profileAssignments: profileAssignments,
            expectedSourceSHA256: expectedSourceSHA256)
    }

    var signingTargets: [String] {
        (edits ?? PackageEditOptions()).signingTargetIdentifiers(
            mainBundleIdentifier: bundleIdentifier,
            nestedBundleIdentifiers: extensionBundleIdentifiers,
            nestedBundlePaths: extensionBundlePaths)
    }

    var displaySigningTargets: [String] {
        var seen = Set<String>()
        return signingTargets.filter { seen.insert($0).inserted }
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
            let label = package.displayName.isEmpty
                ? package.sourceURL.lastPathComponent : package.displayName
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
            if targets.contains(where: { !BundleIdentifierPolicy.isValid($0) }) {
                errors.append(
                    "\(label): the app or extension bundle identifier is invalid after the requested edits.")
            }
            if Set(targets).count != targets.count {
                errors.append(
                    "\(label): bundle identifiers must be unique across the app and its extensions.")
            }
            let assignments = package.profileAssignments
            for target in package.displaySigningTargets {
                guard let uuid = assignments[target],
                    !uuid.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                else {
                    errors.append("\(label): choose a provisioning profile for \(target).")
                    continue
                }
            }
            if assignments.keys.contains(where: { !package.signingTargets.contains($0) }) {
                errors.append(
                    "\(label): one or more profile assignments do not match a package bundle target.")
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
