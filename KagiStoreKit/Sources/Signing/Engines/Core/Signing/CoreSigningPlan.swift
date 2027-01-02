//
//  CoreSigningPlan.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Immutable, deterministic pre-execution plan produced by Core.
///
/// The plan validates package and output boundaries before any signer is
/// allowed to mutate a staged copy. It is deliberately independent of UI
/// state and can be inspected by tests and diagnostics.
public struct CoreSigningPlan: Sendable, Equatable {
    public let bundleIdentifier: String
    public let inputBundleIdentifier: String
    public let inputByteCount: Int64
    public let inputSHA256: String
    public let requiredCapabilities: SigningCapabilities
    public let injectionCount: Int
    public let nestedProfileCount: Int
    public let profileAssignments: [ProfileAssignment]
    public let stages: [Stage]

    public struct ProfileAssignment: Sendable, Equatable {
        public let bundleIdentifier: String
        public let profileUUID: String
        public let isMainBundle: Bool
    }

    /// Resolves nested profile assignments without guessing. Automatic
    /// selection is permitted only when exactly one preferred, eligible
    /// profile covers a target; explicit user assignments must cover every
    /// target and must match the candidate set.
    static func resolveProfileAssignmentUUIDs(
        signingTargets: [String],
        mainBundleIdentifier: String,
        mainProfileUUID: String,
        explicitAssignments: [String: String],
        candidateProfileUUIDsByBundle: [String: [String]],
        allowsImplicitProfileSelection: Bool
    ) throws -> [String: String] {
        guard !signingTargets.isEmpty,
            Set(signingTargets).count == signingTargets.count,
            signingTargets.first == mainBundleIdentifier,
            !mainProfileUUID.isEmpty
        else {
            throw StoreError.profileUnavailable("The signing target list is invalid.")
        }

        if !explicitAssignments.isEmpty && !allowsImplicitProfileSelection {
            guard Set(explicitAssignments.keys) == Set(signingTargets),
                explicitAssignments[mainBundleIdentifier] == mainProfileUUID
            else {
                throw StoreError.profileUnavailable(
                    "Explicit profile assignments must cover every signing target and retain the selected main profile.")
            }
        }

        var resolved = [mainBundleIdentifier: mainProfileUUID]
        for bundleIdentifier in signingTargets.dropFirst() {
            let candidates = candidateProfileUUIDsByBundle[bundleIdentifier] ?? []
            guard !candidates.isEmpty, Set(candidates).count == candidates.count else {
                throw StoreError.profileUnavailable(
                    "No unique eligible profile candidate set exists for nested bundle \(bundleIdentifier).")
            }
            let selectedUUID: String
            if let explicitUUID = explicitAssignments[bundleIdentifier] {
                guard candidates.contains(explicitUUID) else {
                    throw StoreError.profileUnavailable(
                        "The explicit profile assignment does not authorize nested bundle \(bundleIdentifier).")
                }
                selectedUUID = explicitUUID
            } else if allowsImplicitProfileSelection, candidates.count == 1,
                let only = candidates.first
            {
                selectedUUID = only
            } else {
                throw StoreError.profileUnavailable(
                    candidates.count > 1
                        ? "Multiple eligible profiles cover nested bundle \(bundleIdentifier); choose one explicitly."
                        : "An explicit profile assignment is required for nested bundle \(bundleIdentifier).")
            }
            guard selectedUUID != mainProfileUUID else {
                throw StoreError.profileUnavailable(
                    "A nested bundle cannot reuse the main app profile.")
            }
            resolved[bundleIdentifier] = selectedUUID
        }
        return resolved
    }

    /// Ensures the reviewed profile map is a one-to-one authorization map for
    /// the exact edited signing targets. Kept pure so its rejection cases can
    /// be exercised without constructing cryptographic identity fixtures.
    static func validateProfileAssignmentCoverage(
        _ assignments: [ProfileAssignment],
        signingTargets: [String],
        mainBundleIdentifier: String,
        mainProfileUUID: String
    ) throws {
        let targetSet = Set(signingTargets)
        guard !signingTargets.isEmpty,
            targetSet.count == signingTargets.count,
            assignments.count == signingTargets.count,
            assignments.allSatisfy({
                !$0.bundleIdentifier.isEmpty && !$0.profileUUID.isEmpty
            })
        else {
            throw StoreError.profileUnavailable(
                "The signing plan must contain one non-empty profile assignment per unique target.")
        }
        let grouped = Dictionary(grouping: assignments, by: \.bundleIdentifier)
        guard grouped.values.allSatisfy({ $0.count == 1 }),
            Set(grouped.keys) == targetSet
        else {
            throw StoreError.profileUnavailable(
                "Profile assignments must match the edited signing targets exactly, without duplicates or omissions.")
        }
        guard let main = grouped[mainBundleIdentifier]?.first,
            main.isMainBundle, main.profileUUID == mainProfileUUID,
            assignments.filter { $0.isMainBundle }.count == 1,
            assignments.filter({ !$0.isMainBundle }).allSatisfy({
                $0.profileUUID != mainProfileUUID
            })
        else {
            throw StoreError.profileUnavailable(
                "The main app must use its selected profile and nested targets must use distinct assignments.")
        }
    }

    public enum Stage: String, Sendable, Equatable {
        case inspect
        case validateIdentity
        case reconcileProfiles
        case stageArchive
        case preparePackageEdits
        case prepareInjections
        case executeSigning
        case verifyOutput
    }

    public static func prepare(for request: SigningRequest) throws -> CoreSigningPlan {
        try Task.checkCancellation()
        guard request.inputURL.isFileURL, request.outputURL.isFileURL else {
            throw StoreError.signingFailed("Core requires local input and output files.")
        }

        let input = request.inputURL.standardizedFileURL
        let output = request.outputURL.standardizedFileURL
        guard input.path != output.path else {
            throw StoreError.signingFailed("The signed output must not overwrite the original IPA.")
        }

        let manager = FileManager.default
        let inputValues = try input.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard inputValues.isRegularFile == true, inputValues.isSymbolicLink != true else {
            throw StoreError.signingFailed("The input package must be a regular, non-symbolic-link file.")
        }
        let attributes = try manager.attributesOfItem(atPath: input.path)
        guard let byteCount = attributes[.size] as? NSNumber, byteCount.int64Value > 0 else {
            throw StoreError.signingFailed("The input package is empty or its size is unavailable.")
        }

        if manager.fileExists(atPath: output.path) {
            let outputValues = try output.resourceValues(
                forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard outputValues.isRegularFile == true,
                outputValues.isSymbolicLink != true
            else {
                throw StoreError.signingFailed(
                    "An existing signing output must be a regular, non-symbolic-link file.")
            }
        }

        let outputDirectory = output.deletingLastPathComponent()
        var isDirectory: ObjCBool = false
        guard manager.fileExists(atPath: outputDirectory.path, isDirectory: &isDirectory),
            isDirectory.boolValue, manager.isWritableFile(atPath: outputDirectory.path)
        else {
            throw StoreError.signingFailed("The output directory does not exist or is not writable.")
        }

        let inputSHA256 = try ArtifactDigest.sha256(at: input).lowercased()
        let inspected = try IPAInspector().inspect(contentsOf: input)
        guard BundleIdentifierPolicy.isValid(inspected.bundleIdentifier) else {
            throw StoreError.signingFailed("The inspected package has an invalid bundle identifier.")
        }
        let signingTargets = SigningEligibility.targets(appInfo: inspected, edits: request.edits)
        guard let mainBundleIdentifier = signingTargets.first,
            BundleIdentifierPolicy.isValid(mainBundleIdentifier),
            Set(signingTargets).count == signingTargets.count
        else {
            throw StoreError.signingFailed(
                "The edited signing targets are missing, invalid, or duplicated.")
        }

        try Task.checkCancellation()
        guard request.identity.isValid(),
            request.identity.certificateKeyMatchVerified
        else {
            throw StoreError.signingFailed(
                "The selected signing identity is expired, incomplete, or its private key is not verified against the certificate.")
        }
        guard request.profile.isValid() else {
            throw StoreError.profileExpired
        }
        guard let teamIdentifier = request.identity.teamIdentifier,
            !teamIdentifier.isEmpty,
            request.profile.covers(bundleIdentifier: mainBundleIdentifier),
            request.profile.matches(teamIdentifier: teamIdentifier)
        else {
            throw StoreError.profileUnavailable(
                "The selected profile does not authorize the edited main bundle identifier and signing team.")
        }

        // Resolve every explicit per-bundle assignment before execution. Core
        // does not infer a nested target's authorization from the main profile.
        let availableProfiles = [request.profile] + request.extensionProfiles
        let profileUUIDs = availableProfiles.map(\.uuid)
        guard Set(profileUUIDs).count == profileUUIDs.count else {
            throw StoreError.profileUnavailable(
                "The selected signing profile set contains duplicate profile UUIDs.")
        }
        let automaticProfileCandidates = Dictionary(
            uniqueKeysWithValues: signingTargets.dropFirst().map { bundleIdentifier in
                let eligible = request.extensionProfiles.filter {
                    $0.isValid()
                        && $0.covers(bundleIdentifier: bundleIdentifier)
                        && $0.matches(teamIdentifier: teamIdentifier)
                        && $0.developerCertificates.contains(request.identity.certificateDER)
                        && $0.isEligible(forDeviceUDID: request.deviceUDID)
                }
                // An explicit user choice may intentionally select a
                // valid wildcard profile even when an exact profile exists.
                // Automatic selection uses the shared exact-before-wildcard
                // preference and still refuses ambiguity.
                let candidates =
                    request.profileAssignments[bundleIdentifier] == nil
                    ? ProfileMatcher.preferredMatches(
                        for: bundleIdentifier, among: eligible)
                    : eligible
                return (bundleIdentifier, candidates.map(\.uuid))
            })
        let resolvedProfileUUIDs = try Self.resolveProfileAssignmentUUIDs(
            signingTargets: signingTargets,
            mainBundleIdentifier: mainBundleIdentifier,
            mainProfileUUID: request.profile.uuid,
            explicitAssignments: request.profileAssignments,
            candidateProfileUUIDsByBundle: automaticProfileCandidates,
            allowsImplicitProfileSelection: request.profileAssignments.isEmpty)
        let plannedAssignments = signingTargets.map { bundleIdentifier in
            ProfileAssignment(
                bundleIdentifier: bundleIdentifier,
                profileUUID: resolvedProfileUUIDs[bundleIdentifier]!,
                isMainBundle: bundleIdentifier == mainBundleIdentifier)
        }
        try Self.validateProfileAssignmentCoverage(
            plannedAssignments,
            signingTargets: signingTargets,
            mainBundleIdentifier: mainBundleIdentifier,
            mainProfileUUID: request.profile.uuid)

        // Parse the override payload now so malformed/non-property-list values
        // are rejected before package staging or signing begins.
        _ = try request.entitlementOverrides.propertyListValues()

        for payload in request.injections {
            try Task.checkCancellation()
            guard payload.isFileURL else {
                throw StoreError.signingFailed("Every injection payload must be a local file.")
            }
            let values = try payload.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey])
            guard values.isSymbolicLink != true,
                values.isRegularFile == true || values.isDirectory == true
            else {
                throw StoreError.signingFailed("An injection payload is missing or has an unsupported file type.")
            }
        }

        var stages: [Stage] = [.inspect, .validateIdentity, .reconcileProfiles, .stageArchive]
        if request.edits?.isEmpty == false { stages.append(.preparePackageEdits) }
        if !request.injections.isEmpty { stages.append(.prepareInjections) }
        stages.append(contentsOf: [.executeSigning, .verifyOutput])

        return CoreSigningPlan(
            bundleIdentifier: mainBundleIdentifier,
            inputBundleIdentifier: inspected.bundleIdentifier,
            inputByteCount: byteCount.int64Value,
            inputSHA256: inputSHA256,
            requiredCapabilities: SigningCompatibility.required(for: request),
            injectionCount: request.injections.count,
            nestedProfileCount: plannedAssignments.filter { !$0.isMainBundle }.count,
            profileAssignments: plannedAssignments,
            stages: stages)
    }
}
