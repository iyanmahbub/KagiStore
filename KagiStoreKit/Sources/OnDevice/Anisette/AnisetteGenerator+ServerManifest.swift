//
//  AnisetteGenerator+ServerManifest.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//

import Foundation

extension AnisetteGenerator {
    public func rankedServerCandidates(
        forSelection selection: String,
        additionalEndpoints: [URL] = []
    ) async -> [URL] {
        let fallback = AnisetteServerCatalog.candidateURLs(forSelection: selection)
        let normalizedSelection = selection.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var candidates = fallback
        if ["", "auto", "default"].contains(normalizedSelection), let manifestURL = endpointManifestURL {
            let cache = AnisetteEndpointManifestCache.shared
            if usesDefaultTransport, let cached = await cache.value(now: .now) {
                candidates = Self.merging(cached, with: fallback)
            } else if let liveCandidates = await fetchManifestCandidates(from: manifestURL) {
                if usesDefaultTransport { await cache.store(liveCandidates, now: .now) }
                candidates = Self.merging(liveCandidates, with: fallback)
            }
        }
        let validAdditional = additionalEndpoints.compactMap { endpoint in
            AnisetteServerCatalog.canonicalServerURL(endpoint.absoluteString)
        }
        candidates = Self.merging(validAdditional, with: candidates)
        let results = await probe(candidates)
        return AnisetteServerPool().orderedHealthyEndpoints(from: results)
    }

    private func probe(_ candidates: [URL]) async -> [AnisetteServerProbeResult] {
        let transport = self.transport
        let timeout = min(requestTimeout, 2.5)
        return await withTaskGroup(of: AnisetteServerProbeResult.self) { group in
            let breaker = AnisetteServerCircuitBreaker.shared
            for endpoint in candidates.prefix(AnisetteServerPool().maximumCandidateCount) {
                guard await breaker.canAttempt(endpoint) else { continue }
                group.addTask {
                    await Self.probe(endpoint, timeout: timeout, transport: transport)
                }
            }
            var results: [AnisetteServerProbeResult] = []
            for await result in group { results.append(result) }
            return results
        }
    }

    private static func probe(
        _ endpoint: URL,
        timeout: TimeInterval,
        transport: @escaping @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)
    ) async -> AnisetteServerProbeResult {
        guard let baseURL = Self.normalizedBaseURL(endpoint),
            var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)
        else {
            return AnisetteServerProbeResult(endpoint: endpoint, latencyMilliseconds: nil, outcome: .unhealthy)
        }
        components.path = baseURL.path + "/v3/client_info"
        guard let url = components.url else {
            return AnisetteServerProbeResult(endpoint: endpoint, latencyMilliseconds: nil, outcome: .unhealthy)
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.httpMethod = "GET"
        request.httpShouldHandleCookies = false
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let clock = ContinuousClock()
        let started = clock.now
        do {
            let (data, response) = try await transport(request)
            let duration = started.duration(to: clock.now)
            let components = duration.components
            let latency = max(
                0,
                Int(
                    (Double(components.seconds) * 1_000
                        + Double(components.attoseconds) / 1_000_000_000_000_000).rounded()))
            let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            let grandSlamCode = (payload?["ec"] as? String) ?? (payload?["ec"] as? NSNumber)?.stringValue
            if response.statusCode != 200 {
                if response.statusCode == 401 || response.statusCode == 503 || grandSlamCode == "-80045" {
                    let failure = AppleIDAuthenticationError(
                        httpStatusCode: response.statusCode,
                        grandSlamCode: grandSlamCode,
                        reason: (payload?["error"] as? String) ?? (payload?["message"] as? String),
                        origin: .anisetteServer
                    )
                    await AnisetteServerCircuitBreaker.shared.recordFailure(failure, for: endpoint)
                }
                return AnisetteServerProbeResult(endpoint: endpoint, latencyMilliseconds: latency, outcome: .unhealthy)
            }
            guard let payload,
                let clientInfo = payload["client_info"] as? String,
                !clientInfo.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                let userAgent = payload["user_agent"] as? String,
                !userAgent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else {
                return AnisetteServerProbeResult(endpoint: endpoint, latencyMilliseconds: latency, outcome: .unhealthy)
            }
            let outcome: AnisetteServerProbeResult.Outcome = latency <= 2_000 ? .healthy : .tooSlow
            return AnisetteServerProbeResult(endpoint: endpoint, latencyMilliseconds: latency, outcome: outcome)
        } catch {
            return AnisetteServerProbeResult(endpoint: endpoint, latencyMilliseconds: nil, outcome: .unhealthy)
        }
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
                Date.now.timeIntervalSince(lastChecked) <= 48 * 60 * 60
            else {
                return nil
            }
            let candidates = Self.verifiedCandidates(from: manifest)
            return candidates.isEmpty ? nil : candidates
        } catch {
            return nil
        }
    }

    private static func verifiedCandidates(from manifest: AnisetteEndpointManifest) -> [URL] {
        let allowedHosts = Set(
            AnisetteServerCatalog.serverURLStrings.compactMap {
                URL(string: $0)?.host?.lowercased()
            })
        let ranked = manifest.servers.sorted {
            if $0.rank == $1.rank { return $0.latencyMs < $1.latencyMs }
            return $0.rank < $1.rank
        }
        var candidates: [URL] = []
        for server in ranked
        where server.protocolVersion == "v3"
            && server.rank > 0 && (0...120_000).contains(server.latencyMs)
        {
            guard let candidate = AnisetteServerCatalog.validatedServerURL(server.url),
                let host = candidate.host?.lowercased(), allowedHosts.contains(host),
                candidate.port == nil, candidate.query == nil, candidate.fragment == nil,
                candidate.path.isEmpty || candidate.path == "/",
                var components = URLComponents(url: candidate, resolvingAgainstBaseURL: false)
            else {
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
        ISO8601DateFormatter().date(from: value)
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
