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
    public let inputByteCount: Int64
    public let requiredCapabilities: SigningCapabilities
    public let injectionCount: Int
    public let nestedProfileCount: Int
    public let stages: [Stage]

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

        let outputDirectory = output.deletingLastPathComponent()
        var isDirectory: ObjCBool = false
        guard manager.fileExists(atPath: outputDirectory.path, isDirectory: &isDirectory),
            isDirectory.boolValue, manager.isWritableFile(atPath: outputDirectory.path)
        else {
            throw StoreError.signingFailed("The output directory does not exist or is not writable.")
        }

        let inspected = try IPAInspector().inspect(contentsOf: input)
        guard BundleIdentifierPolicy.isValid(inspected.bundleIdentifier) else {
            throw StoreError.signingFailed("The inspected package has an invalid bundle identifier.")
        }

        try Task.checkCancellation()
        guard request.identity.isValid() else {
            throw StoreError.signingFailed("The selected signing identity is expired, not yet valid, or incomplete.")
        }
        guard request.profile.isValid() else {
            throw StoreError.profileExpired
        }
        guard let teamIdentifier = request.identity.teamIdentifier,
            !teamIdentifier.isEmpty,
            request.profile.covers(bundleIdentifier: inspected.bundleIdentifier),
            request.profile.matches(teamIdentifier: teamIdentifier)
        else {
            throw StoreError.profileUnavailable(
                "The selected profile does not authorize the inspected bundle identifier and signing team.")
        }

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
            bundleIdentifier: inspected.bundleIdentifier,
            inputByteCount: byteCount.int64Value,
            requiredCapabilities: SigningCompatibility.required(for: request),
            injectionCount: request.injections.count,
            nestedProfileCount: request.extensionProfiles.count,
            stages: stages)
    }
}
