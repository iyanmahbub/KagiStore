// Copyright (c) KagiStore. All rights reserved.

import Foundation

/// Public, non-secret metadata for a named GitHub credential.
public struct GitHubTokenDescriptor: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public var name: String
    public var addedAt: Date

    public init(id: UUID = UUID(), name: String, addedAt: Date = .now) {
        self.id = id
        self.name = name
        self.addedAt = addedAt
    }
}

/// Errors for safe GitHub token CRUD and per-app credential selection.
public enum GitHubTokenRegistryError: Error, Equatable, LocalizedError, Sendable {
    case emptyName
    case emptyToken
    case missingToken
    case invalidReplacement
    case replacementRequired(referencedApps: [UUID])

    public var errorDescription: String? {
        switch self {
        case .emptyName: "Enter a name for this GitHub token."
        case .emptyToken: "Enter a GitHub token value."
        case .missingToken: "The selected GitHub token no longer exists."
        case .invalidReplacement: "Choose a different saved GitHub token as the replacement."
        case .replacementRequired: "This token is assigned to apps. Choose a replacement before deleting it."
        }
    }
}

private struct GitHubTokenRegistryMetadata: Codable, Sendable {
    var tokens: [GitHubTokenDescriptor] = []
    var defaultTokenID: UUID?
    var appOverrides: [String: UUID] = [:]
}

/// Stores token values in the Keychain and only names, default selection, and app references in preferences.
public actor GitHubTokenRegistry {
    private let vault: any SecretVaulting
    private let defaults: UserDefaults
    private let metadataKey: String
    private var metadata: GitHubTokenRegistryMetadata

    public init(
        vault: any SecretVaulting = KeychainVault(service: "com.kagistore.github-tokens"),
        defaults: UserDefaults = .standard,
        metadataKey: String = "kagistore.github-token-registry.v1"
    ) {
        self.vault = vault
        self.defaults = defaults
        self.metadataKey = metadataKey
        if let data = defaults.data(forKey: metadataKey),
           let restored = try? JSONDecoder().decode(GitHubTokenRegistryMetadata.self, from: data) {
            metadata = restored
        } else {
            metadata = GitHubTokenRegistryMetadata()
        }
    }

    public func tokens() -> [GitHubTokenDescriptor] { metadata.tokens }
    public func defaultTokenID() -> UUID? { metadata.defaultTokenID }
    public func tokenIDOverride(for appID: UUID) -> UUID? { metadata.appOverrides[appID.uuidString] }

    public func appsReferencingToken(_ tokenID: UUID) -> [UUID] {
        metadata.appOverrides.compactMap { key, value in
            value == tokenID ? UUID(uuidString: key) : nil
        }.sorted { $0.uuidString < $1.uuidString }
    }

    @discardableResult
    public func add(name: String, token: String, makeDefault: Bool = false) async throws -> GitHubTokenDescriptor {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty else { throw GitHubTokenRegistryError.emptyName }
        guard !cleanToken.isEmpty else { throw GitHubTokenRegistryError.emptyToken }
        let descriptor = GitHubTokenDescriptor(name: cleanName)
        try await vault.save(Data(cleanToken.utf8), for: Self.key(for: descriptor.id))
        metadata.tokens.append(descriptor)
        if makeDefault || metadata.defaultTokenID == nil { metadata.defaultTokenID = descriptor.id }
        persist()
        return descriptor
    }

    public func replace(id: UUID, name: String, token: String) async throws {
        guard metadata.tokens.contains(where: { $0.id == id }) else { throw GitHubTokenRegistryError.missingToken }
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty else { throw GitHubTokenRegistryError.emptyName }
        guard !cleanToken.isEmpty else { throw GitHubTokenRegistryError.emptyToken }
        try await vault.save(Data(cleanToken.utf8), for: Self.key(for: id))
        if let index = metadata.tokens.firstIndex(where: { $0.id == id }) {
            metadata.tokens[index].name = cleanName
        }
        persist()
    }

    public func rename(id: UUID, name: String) throws {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty else { throw GitHubTokenRegistryError.emptyName }
        guard let index = metadata.tokens.firstIndex(where: { $0.id == id }) else {
            throw GitHubTokenRegistryError.missingToken
        }
        metadata.tokens[index].name = cleanName
        persist()
    }

    public func setDefault(_ id: UUID?) throws {
        if let id, !metadata.tokens.contains(where: { $0.id == id }) {
            throw GitHubTokenRegistryError.missingToken
        }
        metadata.defaultTokenID = id
        persist()
    }

    /// An explicit app override takes precedence over the global default. Nil removes only this app override.
    public func setOverride(_ tokenID: UUID?, for appID: UUID) throws {
        if let tokenID, !metadata.tokens.contains(where: { $0.id == tokenID }) {
            throw GitHubTokenRegistryError.missingToken
        }
        if let tokenID {
            metadata.appOverrides[appID.uuidString] = tokenID
        } else {
            metadata.appOverrides[appID.uuidString] = nil
        }
        persist()
    }

    public func token(for appID: UUID? = nil) async throws -> String? {
        let selectedID = appID.flatMap { metadata.appOverrides[$0.uuidString] } ?? metadata.defaultTokenID
        guard let selectedID else { return nil }
        guard metadata.tokens.contains(where: { $0.id == selectedID }) else {
            throw GitHubTokenRegistryError.missingToken
        }
        guard let data = try await vault.data(for: Self.key(for: selectedID)),
              let value = String(data: data, encoding: .utf8) else {
            throw GitHubTokenRegistryError.missingToken
        }
        return value
    }

    /// Deleting a referenced token requires a valid replacement and atomically reassigns every app override.
    public func delete(id: UUID, replacingWith replacementID: UUID? = nil) async throws {
        guard metadata.tokens.contains(where: { $0.id == id }) else { throw GitHubTokenRegistryError.missingToken }
        let referencedApps = metadata.appOverrides.compactMap { key, value -> UUID? in
            value == id ? UUID(uuidString: key) : nil
        }
        if !referencedApps.isEmpty {
            guard let replacementID else {
                throw GitHubTokenRegistryError.replacementRequired(referencedApps: referencedApps.sorted { $0.uuidString < $1.uuidString })
            }
            guard replacementID != id,
                  metadata.tokens.contains(where: { $0.id == replacementID }) else {
                throw GitHubTokenRegistryError.invalidReplacement
            }
            for appID in referencedApps { metadata.appOverrides[appID.uuidString] = replacementID }
        }
        try await vault.delete(Self.key(for: id))
        metadata.tokens.removeAll { $0.id == id }
        if metadata.defaultTokenID == id { metadata.defaultTokenID = metadata.tokens.first?.id }
        persist()
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(metadata) else { return }
        defaults.set(data, forKey: metadataKey)
    }

    private static func key(for id: UUID) -> String { "github.personal-access-token.\(id.uuidString)" }
}
