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

    public enum Stage: String, Sendable, Equatable {
        case inspect
        case validateIdentity
        case reconcileProfiles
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

        let inputSHA256 = try InstallPipeline.artifactSHA256(at: input).lowercased()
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
                "The selected profile does not authorize the inspected bundle identifier and signing team.")
        }

        // Resolve every explicit per-bundle assignment before execution. Core
        // does not infer a nested target's authorization from the main profile.
        let availableProfiles = [request.profile] + request.extensionProfiles
        let profileUUIDs = availableProfiles.map(\.uuid)
        guard Set(profileUUIDs).count == profileUUIDs.count else {
            throw StoreError.profileUnavailable(
                "The selected signing profile set contains duplicate profile UUIDs.")
        }
        var plannedAssignments: [ProfileAssignment] = []
        if request.profileAssignments.isEmpty {
            plannedAssignments.append(
                ProfileAssignment(
                    bundleIdentifier: mainBundleIdentifier,
                    profileUUID: request.profile.uuid,
                    isMainBundle: true))
        } else {
            for bundleIdentifier in request.profileAssignments.keys.sorted() {
                guard BundleIdentifierPolicy.isValid(bundleIdentifier),
                    let uuid = request.profileAssignments[bundleIdentifier],
                    let index = availableProfiles.firstIndex(where: { $0.uuid == uuid })
                else {
                    throw StoreError.profileUnavailable(
                        "A selected per-bundle profile assignment is missing or invalid for \(bundleIdentifier).")
                }
                let selected = availableProfiles[index]
                guard bundleIdentifier == inspected.bundleIdentifier
                    || selected.uuid != request.profile.uuid
                else {
                    throw StoreError.profileUnavailable(
                        "A nested bundle cannot reuse the main app profile as its dedicated profile assignment.")
                }
                guard selected.isValid(),
                    selected.covers(bundleIdentifier: bundleIdentifier),
                    selected.matches(teamIdentifier: teamIdentifier)
                else {
                    throw StoreError.profileUnavailable(
                        "The selected profile does not authorize \(bundleIdentifier) for the active signing team.")
                }
                plannedAssignments.append(
                    ProfileAssignment(
                        bundleIdentifier: bundleIdentifier,
                        profileUUID: selected.uuid,
                        isMainBundle: bundleIdentifier == mainBundleIdentifier))
            }
            guard plannedAssignments.contains(where: {
                $0.isMainBundle && $0.bundleIdentifier == mainBundleIdentifier
                    && $0.profileUUID == request.profile.uuid
            }) else {
                throw StoreError.profileUnavailable(
                    "The main app must be explicitly assigned its selected provisioning profile.")
            }
            guard Set(plannedAssignments.map(\.bundleIdentifier)) == Set(signingTargets) else {
                throw StoreError.profileUnavailable(
                    "Every edited app and nested bundle must have exactly one reviewed provisioning-profile assignment.")
            }
        }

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

        var stages: [Stage] = [.inspect, .validateIdentity, .reconcileProfiles]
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
            nestedProfileCount: request.extensionProfiles.count,
            profileAssignments: plannedAssignments,
            stages: stages)
    }
}
