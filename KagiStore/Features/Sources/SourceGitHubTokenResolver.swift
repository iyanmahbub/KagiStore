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
        let appsByBundleIdentifier = Dictionary(grouping: installedApps) {
            $0.bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }
        var result: [UUID: String] = [:]
        for source in sources where source.url.host?.lowercased() == "github.com" {
            let app = source.githubBundleIdentifier.flatMap { bundleID in
                appsByBundleIdentifier[bundleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()]?.first
            }
            if let token = try? await registry.token(for: app?.id) {
                result[source.id] = token
            }
        }
        return result
    }
}
