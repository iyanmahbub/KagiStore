// Copyright (c) KagiStore. All rights reserved.

import Foundation
import Signing
import SigningModels
import Storage

struct StagedExtensionProfileAssignments: Sendable {
    let assignments: [ExtensionProvisioningAssignment]
    let directory: URL?
}

enum ExtensionProfileAssignmentError: LocalizedError {
    case teamMismatch
    case profileUnavailable(UUID)

    var errorDescription: String? {
        switch self {
        case .teamMismatch:
            "Choose an extension profile from the selected signing team."
        case .profileUnavailable(let id):
            "The provisioning profile selected for extension signing (\(id.uuidString)) is unavailable in Keychain."
        }
    }
}

/// Copies selected encrypted profile blobs to short-lived files for the synchronous signing service API.
enum ExtensionProfileAssignmentStager {
    static func stage(
        selectedProfileIDs: [String: UUID],
        extensionIdentifiers: [String],
        eligibleProfileIDs: Set<UUID>,
        vault: KeychainVault
    ) async throws -> StagedExtensionProfileAssignments {
        let selections = selectedProfileIDs
            .filter { extensionIdentifiers.contains($0.key) }
            .sorted { $0.key < $1.key }
        guard !selections.isEmpty else {
            return StagedExtensionProfileAssignments(assignments: [], directory: nil)
        }

        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("KagiExtensionProfiles-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        do {
            var assignments: [ExtensionProvisioningAssignment] = []
            for (extensionIdentifier, certificateID) in selections {
                try Task.checkCancellation()
                guard eligibleProfileIDs.contains(certificateID) else {
                    throw ExtensionProfileAssignmentError.teamMismatch
                }
                guard let profileData = try await vault.data(
                    for: CertificateVaultKeys.provision(certificateID)
                ), !profileData.isEmpty, profileData.count <= 32 * 1_024 * 1_024 else {
                    throw ExtensionProfileAssignmentError.profileUnavailable(certificateID)
                }
                let profileURL = directory.appendingPathComponent("extension-\(UUID().uuidString).mobileprovision")
                try profileData.write(to: profileURL, options: [.atomic, .completeFileProtection])
                assignments.append(ExtensionProvisioningAssignment(
                    extensionIdentifier: extensionIdentifier,
                    mobileProvisionURL: profileURL
                ))
            }
            return StagedExtensionProfileAssignments(assignments: assignments, directory: directory)
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }
}
