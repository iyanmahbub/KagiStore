//
//  ProvisionedAnisetteProvider.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Generates Anisette v3 headers from a user-configured endpoint or the
/// user's saved endpoint pool. Each endpoint has its own credential-vault
/// identity unless a verified compatibility declaration is available.
public struct ProvisionedAnisetteProvider: AnisetteProvider {
    private let serverURL: URL?
    private let vault: CredentialVault
    private let generator: AnisetteGenerator
    private let deviceName: String?

    public init(
        serverURL: URL?, vault: CredentialVault,
        generator: AnisetteGenerator = AnisetteGenerator(),
        deviceName: String? = nil
    ) {
        self.serverURL = serverURL
        self.vault = vault
        self.generator = generator
        self.deviceName = deviceName
    }

    /// Returns the complete generated identity, including the exact endpoint
    /// that produced it. Callers persisting Apple sessions must retain this URL:
    /// ADI state is endpoint-specific unless a signed compatibility contract says otherwise.
    public func bundle() async throws -> AnisetteHeaderBundle {
        let selection =
            serverURL?.absoluteString
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? "auto"
        let isAutomatic = ["", "auto", "default"].contains(selection.lowercased())
        let endpoint =
            isAutomatic
            ? nil
            : AnisetteServerURL.validatedServerURL(selection)
        guard isAutomatic || endpoint != nil else {
            throw AnisetteGenerator.GenerationError.invalidServerURL
        }
        let existing = endpoint.map { AnisetteRecordVault.load(serverURL: $0, vault: vault) } ?? nil
        let perServerRecords =
            isAutomatic
            ? Dictionary(
                uniqueKeysWithValues: AnisetteServerCatalog.savedUserEndpoints().compactMap { url in
                    AnisetteRecordVault.load(serverURL: url, vault: vault, allowLegacyHostFallback: false).map {
                        (url.absoluteString, $0)
                    }
                })
            : [:]
        let result =
            try await
            (isAutomatic
            ? generator.headersFromCandidates(
                selection: "auto",
                deviceName: deviceName,
                existingRecordsByServer: perServerRecords)
            : generator.headers(
                serverURL: endpoint!,
                existingRecord: existing,
                deviceName: deviceName))
        guard let resultURL = result.serverURL ?? endpoint,
            AnisetteServerURL.validatedServerURL(resultURL.absoluteString) != nil
        else {
            throw AnisetteGenerator.GenerationError.invalidServerURL
        }
        try AnisetteRecordVault.save(result.record, serverURL: resultURL, vault: vault)
        var bundle = result.bundle
        bundle.serverURL = resultURL
        return bundle
    }

    /// Compatibility API for callers that only need request headers.
    public func headers() async throws -> [String: String] {
        let generated = try await bundle()
        var output = generated.headers
        output["User-Agent"] = generated.userAgent
        output["X-MMe-Client-Info"] = generated.clientInfo
        return output
    }
}
