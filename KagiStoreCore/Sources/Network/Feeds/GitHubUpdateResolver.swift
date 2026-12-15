// Copyright (c) KagiStore. All rights reserved.

import Foundation
import Signing
import Storage

/// Case-insensitive wildcard matcher used for release assets and workflow artifacts.
public enum GitHubAssetNameMatcher {
    public static func matches(_ filename: String, pattern: String) -> Bool {
        let name = Array(filename.lowercased())
        let mask = Array(pattern.lowercased())
        var previous = Array(repeating: false, count: name.count + 1)
        previous[0] = true
        for character in mask {
            var current = Array(repeating: false, count: name.count + 1)
            if character == "*" { current[0] = previous[0] }
            for index in name.indices.map({ $0 + 1 }) {
                switch character {
                case "*": current[index] = previous[index] || current[index - 1]
                case "?": current[index] = previous[index - 1]
                default: current[index] = previous[index - 1] && name[index - 1] == character
                }
            }
            previous = current
        }
        return previous[name.count]
    }
}

/// Compares GitHub release/build identities even when marketing versions are intentionally reused.
public enum GitHubBuildBaseline {
    public static func isCandidateNewer(
        installedVersion: String,
        installedIdentifier: String?,
        candidateVersion: String,
        candidateIdentifier: String?
    ) -> Bool {
        if PreSignValidator.compareVersions(installedVersion, isLessThan: candidateVersion) { return true }
        if PreSignValidator.compareVersions(candidateVersion, isLessThan: installedVersion) { return false }
        guard let candidateIdentifier else { return false }
        guard let installedIdentifier else { return true }
        guard installedIdentifier != candidateIdentifier else { return false }
        if let oldNumber = trailingNumber(installedIdentifier),
           let newNumber = trailingNumber(candidateIdentifier) {
            return newNumber > oldNumber
        }
        return true
    }

    private static func trailingNumber(_ value: String) -> UInt64? {
        if value.hasPrefix("actions:run:"),
           let runID = value.split(separator: ":").dropFirst(2).first,
           let number = UInt64(runID) {
            return number
        }
        let digits = value.reversed().prefix(while: \.isNumber).reversed()
        guard !digits.isEmpty else { return nil }
        return UInt64(String(digits))
    }
}

public enum GitHubUpdateResolverError: Error, LocalizedError, Equatable, Sendable {
    case invalidRepositoryURL
    case workflowNotFound(String)
    case httpStatus(Int)
    case invalidResponse

    public var errorDescription: String? {
        switch self {
        case .invalidRepositoryURL: "Enter a GitHub owner/repository URL."
        case .workflowNotFound(let workflow): "GitHub Actions workflow '\(workflow)' was not found in this repository."
        case .httpStatus(let status): "GitHub returned HTTP \(status)."
        case .invalidResponse: "GitHub returned an invalid update response."
        }
    }
}

/// Resolves downloadable app releases or successful workflow artifacts for a GitHub repository.
public struct GitHubUpdateResolver: Sendable {
    private let session: URLSession

    public init(session: URLSession = .shared) { self.session = session }

    public func releases(
        repositoryURL: URL,
        bundleIdentifier: String,
        assetPattern: String = "*.ipa",
        token: String? = nil,
        sourceID: UUID = UUID()
    ) async throws -> [AppPackage] {
        let repo = try Self.repositoryPath(repositoryURL)
        let url = URL(string: "https://api.github.com/repos/\(repo)/releases?per_page=100")!
        let releases: [Release] = try await get(url, token: token)
        return releases.compactMap { release in
            guard let asset = release.assets.first(where: {
                ($0.state == nil || $0.state == "uploaded")
                    && GitHubAssetNameMatcher.matches($0.name, pattern: assetPattern)
            }),
                  let downloadURL = URL(string: asset.browserDownloadURL) else { return nil }
            let version = [release.tagName, release.name]
                .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first { !$0.isEmpty } ?? "Unknown"
            let identifier = "release:\(release.id):asset:\(asset.id)"
            return AppPackage(
                name: release.name?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                    ? release.name ?? bundleIdentifier
                    : bundleIdentifier,
                bundleIdentifier: bundleIdentifier,
                version: version,
                buildNumber: String(asset.id),
                updateIdentifier: identifier,
                downloadURL: downloadURL,
                sourceID: sourceID,
                releaseNotes: release.body,
                releaseDate: Self.parseDate(release.publishedAt ?? release.createdAt ?? "")
            )
        }.sorted { lhs, rhs in
            GitHubBuildBaseline.isCandidateNewer(
                installedVersion: rhs.version,
                installedIdentifier: rhs.updateIdentifier,
                candidateVersion: lhs.version,
                candidateIdentifier: lhs.updateIdentifier
            )
        }
    }

    public func workflowArtifacts(
        repositoryURL: URL,
        bundleIdentifier: String,
        marketingVersion: String,
        workflow: String,
        branch: String,
        assetPattern: String = "*.ipa",
        token: String? = nil,
        sourceID: UUID = UUID(),
        maximumRuns: Int = 25
    ) async throws -> [AppPackage] {
        let repo = try Self.repositoryPath(repositoryURL)
        let workflowsURL = URL(string: "https://api.github.com/repos/\(repo)/actions/workflows?per_page=100")!
        let workflowResponse: WorkflowList = try await get(workflowsURL, token: token)
        guard let selectedWorkflow = workflowResponse.workflows.first(where: {
            String($0.id) == workflow || $0.name.caseInsensitiveCompare(workflow) == .orderedSame
                || $0.path.caseInsensitiveCompare(workflow) == .orderedSame
                || URL(fileURLWithPath: $0.path).lastPathComponent.caseInsensitiveCompare(workflow) == .orderedSame
        }) else {
            throw GitHubUpdateResolverError.workflowNotFound(workflow)
        }
        var components = URLComponents(string: "https://api.github.com/repos/\(repo)/actions/workflows/\(selectedWorkflow.id)/runs")!
        components.queryItems = [
            URLQueryItem(name: "branch", value: branch),
            URLQueryItem(name: "status", value: "success"),
            URLQueryItem(name: "per_page", value: String(min(maximumRuns, 100)))
        ]
        let runsResponse: WorkflowRunList = try await get(components.url!, token: token)
        let runs = runsResponse.workflowRuns
            .filter { $0.headBranch == branch && $0.conclusion == "success" }
            .prefix(max(1, maximumRuns))
        var packages: [AppPackage] = []
        for run in runs {
            let artifactsURL = URL(string: "https://api.github.com/repos/\(repo)/actions/runs/\(run.id)/artifacts?per_page=100")!
            let artifactsResponse: ArtifactList = try await get(artifactsURL, token: token)
            for artifact in artifactsResponse.artifacts where !artifact.expired
                && GitHubAssetNameMatcher.matches(artifact.name, pattern: assetPattern) {
                guard let downloadURL = URL(string: artifact.archiveDownloadURL) else { continue }
                let identifier = "actions:run:\(run.id):artifact:\(artifact.id)"
                packages.append(AppPackage(
                    name: artifact.name,
                    bundleIdentifier: bundleIdentifier,
                    version: marketingVersion,
                    buildNumber: String(run.runNumber),
                    updateIdentifier: identifier,
                    downloadURL: downloadURL,
                    sourceID: sourceID,
                    releaseDate: Self.parseDate(run.createdAt)
                ))
            }
        }
        return packages.sorted { lhs, rhs in
            GitHubBuildBaseline.isCandidateNewer(
                installedVersion: rhs.version,
                installedIdentifier: rhs.updateIdentifier,
                candidateVersion: lhs.version,
                candidateIdentifier: lhs.updateIdentifier
            )
        }
    }

    private func get<Response: Decodable & Sendable>(_ url: URL, token: String?) async throws -> Response {
        var request = URLRequest(url: url)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        if let token, !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw GitHubUpdateResolverError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else {
            throw GitHubUpdateResolverError.httpStatus(http.statusCode)
        }
        do { return try JSONDecoder().decode(Response.self, from: data) }
        catch { throw GitHubUpdateResolverError.invalidResponse }
    }

    private static func repositoryPath(_ url: URL) throws -> String {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == "https",
              components.host?.lowercased() == "github.com",
              components.user == nil,
              components.password == nil else { throw GitHubUpdateResolverError.invalidRepositoryURL }
        let parts = components.path.split(separator: "/")
        guard parts.count >= 2 else { throw GitHubUpdateResolverError.invalidRepositoryURL }
        let owner = String(parts[0])
        let rawName = String(parts[1])
        let name = rawName.hasSuffix(".git") ? String(rawName.dropLast(4)) : rawName
        guard [owner, name].allSatisfy({ $0.range(of: #"^[A-Za-z0-9_.-]+$"#, options: .regularExpression) != nil }) else {
            throw GitHubUpdateResolverError.invalidRepositoryURL
        }
        return "\(owner)/\(name)"
    }

    private static func parseDate(_ value: String) -> Date? {
        ISO8601DateFormatter().date(from: value)
    }

    private struct Release: Decodable, Sendable {
        let id: Int64
        let name: String?
        let tagName: String?
        let body: String?
        let createdAt: String?
        let publishedAt: String?
        let assets: [ReleaseAsset]

        enum CodingKeys: String, CodingKey {
            case id, name, body, assets
            case tagName = "tag_name"
            case createdAt = "created_at"
            case publishedAt = "published_at"
        }
    }

    private struct ReleaseAsset: Decodable, Sendable {
        let id: Int64
        let name: String
        let browserDownloadURL: String
        let state: String?
        enum CodingKeys: String, CodingKey {
            case id, name, state
            case browserDownloadURL = "browser_download_url"
        }
    }

    private struct WorkflowList: Decodable, Sendable { let workflows: [Workflow] }
    private struct Workflow: Decodable, Sendable { let id: Int64; let name: String; let path: String }
    private struct WorkflowRunList: Decodable, Sendable { let workflowRuns: [WorkflowRun]; enum CodingKeys: String, CodingKey { case workflowRuns = "workflow_runs" } }
    private struct WorkflowRun: Decodable, Sendable {
        let id: Int64
        let runNumber: Int
        let headBranch: String
        let conclusion: String?
        let createdAt: String
        enum CodingKeys: String, CodingKey {
            case id, conclusion
            case runNumber = "run_number"
            case headBranch = "head_branch"
            case createdAt = "created_at"
        }
    }
    private struct ArtifactList: Decodable, Sendable { let artifacts: [Artifact] }
    private struct Artifact: Decodable, Sendable {
        let id: Int64
        let name: String
        let archiveDownloadURL: String
        let expired: Bool
        enum CodingKeys: String, CodingKey {
            case id, name, expired
            case archiveDownloadURL = "archive_download_url"
        }
    }
}
