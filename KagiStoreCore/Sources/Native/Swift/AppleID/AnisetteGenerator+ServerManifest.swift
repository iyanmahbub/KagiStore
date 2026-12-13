// Copyright (c) KagiStore. All rights reserved.

import Foundation

extension AnisetteGenerator {
    /// Returns fresh manifest-ranked endpoints first, followed by the built-in catalog fallback.
    public func rankedServerCandidates(forSelection selection: String) async -> [URL] {
        let fallback = AnisetteServerCatalog.candidateURLs(forSelection: selection)
        let normalizedSelection = selection.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard ["", "auto", "default"].contains(normalizedSelection),
              let manifestURL = endpointManifestURL else {
            return fallback
        }

        let cache = AnisetteEndpointManifestCache.shared
        if usesDefaultTransport, let cached = await cache.value(now: .now) {
            return Self.merging(cached, with: fallback)
        }
        guard let liveCandidates = await fetchManifestCandidates(from: manifestURL) else {
            return fallback
        }
        if usesDefaultTransport {
            await cache.store(liveCandidates, now: .now)
        }
        return Self.merging(liveCandidates, with: fallback)
    }

    private func fetchManifestCandidates(from manifestURL: URL) async -> [URL]? {
        var request = URLRequest(
            url: manifestURL,
            cachePolicy: .reloadIgnoringLocalCacheData,
            timeoutInterval: 2
        )
        request.httpMethod = "GET"
        request.httpShouldHandleCookies = false
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        do {
            let (data, response) = try await transport(request)
            guard response.statusCode == 200, data.count <= 65_536,
                  let manifest = try? JSONDecoder().decode(AnisetteEndpointManifest.self, from: data),
                  manifest.schemaVersion == 1,
                  let lastChecked = Self.parseManifestDate(manifest.lastCheckedUtc),
                  Date.now.timeIntervalSince(lastChecked) >= 0,
                  Date.now.timeIntervalSince(lastChecked) <= 48 * 60 * 60 else {
                return nil
            }
            let candidates = Self.verifiedCandidates(from: manifest)
            return candidates.isEmpty ? nil : candidates
        } catch {
            return nil
        }
    }

    private static func verifiedCandidates(from manifest: AnisetteEndpointManifest) -> [URL] {
        let allowedHosts = Set(AnisetteServerCatalog.serverURLStrings.compactMap {
            URL(string: $0)?.host?.lowercased()
        })
        let ranked = manifest.servers.sorted {
            if $0.rank == $1.rank { return $0.latencyMs < $1.latencyMs }
            return $0.rank < $1.rank
        }
        var candidates: [URL] = []
        for server in ranked where server.protocolVersion == "v3"
            && server.rank > 0 && (0...120_000).contains(server.latencyMs) {
            guard let candidate = AnisetteServerCatalog.validatedServerURL(server.url),
                  let host = candidate.host?.lowercased(), allowedHosts.contains(host),
                  candidate.port == nil, candidate.query == nil, candidate.fragment == nil,
                  candidate.path.isEmpty || candidate.path == "/",
                  var components = URLComponents(url: candidate, resolvingAgainstBaseURL: false) else {
                continue
            }
            components.path = ""
            if let normalized = components.url, !candidates.contains(normalized) {
                candidates.append(normalized)
            }
        }
        return candidates
    }

    private static func merging(_ preferred: [URL], with fallback: [URL]) -> [URL] {
        var seen = Set<String>()
        return (preferred + fallback).filter { seen.insert($0.absoluteString).inserted }
    }

    private static func parseManifestDate(_ value: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        return formatter.date(from: value)
    }
}

private struct AnisetteEndpointManifest: Decodable {
    struct Server: Decodable {
        let url: String
        let protocolVersion: String
        let latencyMs: Int
        let rank: Int
    }

    let schemaVersion: Int
    let lastCheckedUtc: String
    let servers: [Server]
}

private actor AnisetteEndpointManifestCache {
    static let shared = AnisetteEndpointManifestCache()

    private var candidates: [URL] = []
    private var expiresAt = Date.distantPast

    func value(now: Date) -> [URL]? {
        guard now < expiresAt, !candidates.isEmpty else { return nil }
        return candidates
    }

    func store(_ candidates: [URL], now: Date) {
        self.candidates = candidates
        expiresAt = now.addingTimeInterval(6 * 60 * 60)
    }
}
