//
//  ProvisionedAnisetteProvider.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Generates Anisette v3 headers only for an explicitly supplied, validated
/// user endpoint and stores the resulting machine provisioning state in the
/// credential vault. It never discovers or selects a third-party server.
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
        guard let selectedURL = serverURL,
            let endpoint = AnisetteServerURL.validatedServerURL(selectedURL.absoluteString)
        else {
            throw AnisetteGenerator.GenerationError.invalidServerURL
        }
        let existing = AnisetteRecordVault.load(serverURL: endpoint, vault: vault)
        let result = try await generator.headers(
            serverURL: endpoint,
            existingRecord: existing,
            deviceName: deviceName)
        try AnisetteRecordVault.save(result.record, serverURL: endpoint, vault: vault)

        var output = result.bundle.headers
        output["User-Agent"] = result.bundle.userAgent
        output["X-MMe-Client-Info"] = result.bundle.clientInfo
        return output
    }
}
