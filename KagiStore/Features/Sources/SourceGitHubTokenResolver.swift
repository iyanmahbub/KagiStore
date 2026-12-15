// Copyright (c) KagiStore. All rights reserved.

import Foundation
import Storage

/// Resolves source requests with the matching app's override, falling back to the global Keychain token.
enum SourceGitHubTokenResolver {
    @MainActor
    static func tokens(
        sources: [StoredRepoSource],
        installedApps: [StoredLibraryApp],
        vault: any SecretVaulting
    ) async -> [UUID: String] {
        let registry = GitHubTokenRegistry(vault: vault)
        var result: [UUID: String] = [:]
        for source in sources where source.url.host?.lowercased() == "github.com" {
            let app = source.githubBundleIdentifier.flatMap { bundleID in
                installedApps.first { $0.bundleIdentifier.caseInsensitiveCompare(bundleID) == .orderedSame }
            }
            if let token = try? await registry.token(for: app?.id) {
                result[source.id] = token
            }
        }
        return result
    }
}
