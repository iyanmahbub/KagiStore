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
                let signedCatalog = try? JSONDecoder().decode(AnisetteSignedCatalog.self, from: data),
                let verifiedCatalog = AnisetteCatalogVerifier.verify(
                    signedCatalog,
                    trustedPublicKeys: AnisetteCatalogTrust.trustedPublicKeys
                )
            else {
                return nil
            }
            await AnisetteVerifiedCatalogCache.shared.store(verifiedCatalog)
            let candidates = Self.verifiedCandidates(from: verifiedCatalog)
            guard !candidates.isEmpty else { return nil }
            if usesDefaultTransport {
                await AnisetteEndpointManifestCache.shared.store(
                    candidates,
                    now: .now,
                    validUntil: verifiedCatalog.expiresAt
                )
            }
            return candidates
        } catch {
            return nil
        }
    }

    private static func verifiedCandidates(from catalog: VerifiedAnisetteCatalog) -> [URL] {
        var seen = Set<String>()
        return catalog.servers.compactMap { server in
            guard let endpoint = AnisetteServerCatalog.validatedServerURL(server.url),
                endpoint.scheme?.lowercased() == "https",
                endpoint.query == nil,
                endpoint.fragment == nil,
                endpoint.path.isEmpty || endpoint.path == "/"
            else { return nil }
            var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false)
            components?.path = ""
            guard let normalized = components?.url,
                seen.insert(normalized.absoluteString).inserted
            else { return nil }
            return normalized
        }
    }

    private static func merging(_ preferred: [URL], with fallback: [URL]) -> [URL] {
        var seen = Set<String>()
        return (preferred + fallback).filter { seen.insert($0.absoluteString).inserted }
    }

}

actor AnisetteEndpointManifestCache {
    static let shared = AnisetteEndpointManifestCache()

    private var candidates: [URL] = []
    private var expiresAt = Date.distantPast

    func value(now: Date) -> [URL]? {
        guard now < expiresAt, !candidates.isEmpty else {
            candidates = []
            expiresAt = .distantPast
            return nil
        }
        return candidates
    }

    /// The local cache lifetime is capped by the signed catalog's expiry.
    /// A refresh interval can never extend the authority granted by the signature.
    func store(_ candidates: [URL], now: Date, validUntil: Date) {
        let localRefreshDeadline = now.addingTimeInterval(6 * 60 * 60)
        let effectiveDeadline = min(localRefreshDeadline, validUntil)
        guard effectiveDeadline > now else {
            self.candidates = []
            expiresAt = .distantPast
            return
        }
        self.candidates = candidates
        expiresAt = effectiveDeadline
    }
}
