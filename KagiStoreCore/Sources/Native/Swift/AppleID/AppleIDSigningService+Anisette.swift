// Copyright (c) KagiStore. All rights reserved.

import Foundation

extension AppleIDSigningService {
    typealias AnisetteHeaderOutput = (bundle: AnisetteHeaderBundle, updatedRecord: AnisetteProvisioningRecord)

    /// Generates Anisette v3 headers through the shared ``AnisetteGenerator`` (with v1 JSON fallback).
    ///
    /// One generation is two requests to the server: its client info, then its machine headers.
    /// Back-to-back requests for the same server and provisioning record share one recent snapshot
    /// (see ``AnisetteSnapshotCache``) unless `allowSnapshotReuse` is `false`, as it is for live probes,
    /// and callers that arrive while a generation is running wait for it instead of starting another.
    public func generateAnisetteHeaders(
        serverURL: URL = Self.defaultAnisetteURL,
        existingRecord: AnisetteProvisioningRecord? = nil,
        requestTimeout: TimeInterval = 30,
        allowSnapshotReuse: Bool = true
    ) async throws -> (bundle: AnisetteHeaderBundle, updatedRecord: AnisetteProvisioningRecord) {
        guard allowSnapshotReuse else {
            return try await requestAnisetteHeaders(
                serverURL: serverURL,
                existingRecord: existingRecord,
                requestTimeout: requestTimeout
            )
        }
        if let cached = await reusableAnisetteSnapshot(serverURL: serverURL, existingRecord: existingRecord) {
            return cached
        }
        let cache = AnisetteSnapshotCache.shared
        await cache.beginGeneration(for: serverURL)
        // The caller that held the turn before this one has stored its snapshot by now.
        if let cached = await reusableAnisetteSnapshot(serverURL: serverURL, existingRecord: existingRecord) {
            await cache.endGeneration(for: serverURL)
            return cached
        }
        do {
            let output = try await requestAnisetteHeaders(
                serverURL: serverURL,
                existingRecord: existingRecord,
                requestTimeout: requestTimeout
            )
            await cache.endGeneration(for: serverURL)
            return output
        } catch {
            await cache.endGeneration(for: serverURL)
            throw error
        }
    }

    private func reusableAnisetteSnapshot(
        serverURL: URL,
        existingRecord: AnisetteProvisioningRecord?
    ) async -> AnisetteHeaderOutput? {
        guard let cached = await AnisetteSnapshotCache.shared.recentSnapshot(
            for: serverURL,
            existingRecord: existingRecord
        ) else { return nil }
        await recordAppleID(
            operation: "anisette-headers",
            stage: "snapshot-reused",
            severity: .trace,
            summary: "Reusing the current machine authentication snapshot.",
            state: ["host": serverURL.host ?? "unknown"]
        )
        return (bundle: cached.bundle, updatedRecord: cached.record)
    }

    /// Asks the server for a new identity and remembers it as the current snapshot.
    private func requestAnisetteHeaders(
        serverURL: URL,
        existingRecord: AnisetteProvisioningRecord?,
        requestTimeout: TimeInterval
    ) async throws -> AnisetteHeaderOutput {
        await recordAppleID(
            operation: "anisette-headers",
            stage: "request-started",
            severity: .trace,
            summary: "Requesting machine authentication headers.",
            state: ["host": serverURL.host ?? "unknown", "scheme": serverURL.scheme ?? "unknown"]
        )
        do {
            let output = try await anisetteGeneratorFactory(requestTimeout).headers(
                serverURL: serverURL,
                existingRecord: existingRecord
            )
            await AnisetteSnapshotCache.shared.store(
                (output.bundle, output.record),
                for: serverURL,
                existingRecord: existingRecord
            )
            await recordAppleID(
                operation: "anisette-headers",
                stage: "completed",
                severity: .info,
                summary: "Machine authentication headers were generated.",
                state: [
                    "host": serverURL.host ?? "unknown",
                    "protocol": output.record.adiPBBase64 == nil ? "v1" : "v3"
                ]
            )
            return (bundle: output.bundle, updatedRecord: output.record)
        } catch {
            await recordAppleIDFailure("anisette-headers", stage: "request-failed", error: error)
            throw error
        }
    }
}
