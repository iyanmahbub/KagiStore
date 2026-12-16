// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation

/// Resolves one profile assignment in a fixed identity precedence and rejects ambiguous inputs.
enum ExtensionProvisioningAssignmentResolver {
    static func resolve(
        bundleIdentifier: String,
        sourceBundleIdentifier: String?,
        bundleFileName: String,
        assignments: [ExtensionProvisioningAssignment]
    ) throws -> ExtensionProvisioningAssignment? {
        var visited = Set<String>()
        let candidates = [bundleIdentifier, sourceBundleIdentifier, bundleFileName].compactMap { $0 }
        for candidate in candidates {
            guard visited.insert(candidate).inserted else { continue }
            let matches = assignments.filter { $0.extensionIdentifier == candidate }
            guard matches.count <= 1 else {
                throw KagiError.invalidInput(
                    "More than one provisioning profile is assigned to extension identity \(candidate)."
                )
            }
            if let match = matches.first {
                return match
            }
        }
        return nil
    }
}
