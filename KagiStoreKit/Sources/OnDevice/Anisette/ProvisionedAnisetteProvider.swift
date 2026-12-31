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

    public func headers() async throws -> [String: String] {
        guard let selectedURL = serverURL else {
            throw AnisetteGenerator.GenerationError.invalidServerURL
        }
        let selection = selectedURL.absoluteString.trimmingCharacters(in: .whitespacesAndNewlines)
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
        guard let resultURL = result.serverURL ?? endpoint else {
            throw AnisetteGenerator.GenerationError.invalidServerURL
        }
        try AnisetteRecordVault.save(result.record, serverURL: resultURL, vault: vault)

        var output = result.bundle.headers
        output["User-Agent"] = result.bundle.userAgent
        output["X-MMe-Client-Info"] = result.bundle.clientInfo
        return output
    }
}
