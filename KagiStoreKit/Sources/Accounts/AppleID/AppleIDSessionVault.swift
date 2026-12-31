//
//  AppleIDSessionVault.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import CryptoKit
import Foundation

/// Persists only native Apple sessions in the device Keychain. The storage key
/// is domain-separated from provider/relay credentials, and the serialized
/// model has no `AccountSession.sessionToken` field or conversion.
public struct AppleIDSessionVault: Sendable {
    private let vault: CredentialVault

    public init(vault: CredentialVault) {
        self.vault = vault
    }

    public func save(_ session: AppleIDNativeSession) throws {
        let identifier = session.grandSlamCredentials.accountIdentifier
        let key = Self.key(for: identifier)
        let data = try JSONEncoder().encode(session)

        let previousData: Data?
        do {
            previousData = try vault.read(forKey: key)
        } catch VaultError.notFound {
            previousData = nil
        }

        let existingIndex: String?
        do {
            existingIndex = try vault.readString(forKey: Self.indexKey)
        } catch VaultError.notFound {
            existingIndex = nil
        }
        var identifiers =
            existingIndex.map {
                $0.split(separator: "\n").map(String.init)
            } ?? []
        guard identifiers.count <= 64,
            identifiers.allSatisfy({ !$0.isEmpty && !$0.contains("\n") })
        else {
            throw VaultError.unexpectedData
        }
        if !identifiers.contains(identifier.adsid) {
            guard identifiers.count < 64 else { throw VaultError.unexpectedData }
            identifiers.append(identifier.adsid)
        }

        try vault.store(data, forKey: key)
        do {
            try vault.store(
                string: identifiers.joined(separator: "\n"),
                forKey: Self.indexKey)
        } catch {
            if let previousData {
                try? vault.store(previousData, forKey: key)
            } else {
                try? vault.delete(forKey: key)
            }
            throw error
        }
    }

    public func loadAll() -> [AppleIDNativeSession] {
        guard let encoded = try? vault.readString(forKey: Self.indexKey),
            encoded.utf8.count <= 16_384
        else { return [] }
        let identifiers = encoded.split(separator: "\n")
        guard identifiers.count <= 64 else { return [] }
        return identifiers.compactMap { rawIdentifier in
            guard let identifier = try? AppleIDAccountIdentifier(adsid: String(rawIdentifier)) else { return nil }
            return try? load(for: identifier)
        }
    }

    public func load(for identifier: AppleIDAccountIdentifier) throws -> AppleIDNativeSession {
        let data = try vault.read(forKey: Self.key(for: identifier))
        guard data.count <= 256 * 1024 else { throw VaultError.unexpectedData }
        return try JSONDecoder().decode(AppleIDNativeSession.self, from: data)
    }

    /// The locally selected Apple Account is an account identifier, not a
    /// relay token or a signing-identity selection. A missing or malformed
    /// pointer is treated as no selection; callers may choose a safe fallback.
    public func activeIdentifier() -> AppleIDAccountIdentifier? {
        guard let raw = try? vault.readString(forKey: Self.activeKey),
            let identifier = try? AppleIDAccountIdentifier(adsid: raw),
            (try? load(for: identifier)) != nil
        else { return nil }
        return identifier
    }

    /// Selects only an account whose native session is already present in the
    /// Keychain. Passing nil clears the local selection without deleting any
    /// account credentials.
    public func setActive(_ identifier: AppleIDAccountIdentifier?) throws {
        guard let identifier else {
            try? vault.delete(forKey: Self.activeKey)
            return
        }
        _ = try load(for: identifier)
        try vault.store(string: identifier.adsid, forKey: Self.activeKey)
    }

    /// The last team explicitly verified against this Apple ID's Developer
    /// Portal session. Team selection is account-scoped and never shared with
    /// relay AccountSession records.
    public func selectedTeamIdentifier(for identifier: AppleIDAccountIdentifier) throws -> String? {
        do {
            let stored = try vault.readString(forKey: Self.teamKey(for: identifier))
            return try AppleDeveloperTeamIdentifier(stored).rawValue
        } catch VaultError.notFound {
            return nil
        }
    }

    public func setSelectedTeamIdentifier(
        _ value: String?,
        for identifier: AppleIDAccountIdentifier
    ) throws {
        let key = Self.teamKey(for: identifier)
        guard let value else {
            do {
                try vault.delete(forKey: key)
            } catch VaultError.notFound {
                // Clearing an absent team is idempotent.
            }
            return
        }
        _ = try load(for: identifier)
        let team = try AppleDeveloperTeamIdentifier(value)
        try vault.store(string: team.rawValue, forKey: key)
    }

    public func remove(for identifier: AppleIDAccountIdentifier) throws {
        let sessionKey = Self.key(for: identifier)
        let teamKey = Self.teamKey(for: identifier)
        let previousSession = try vault.read(forKey: sessionKey)

        let previousIndex: String?
        do {
            previousIndex = try vault.readString(forKey: Self.indexKey)
        } catch VaultError.notFound {
            previousIndex = nil
        }
        let identifiers =
            previousIndex.map {
                $0.split(separator: "\n").map(String.init)
            } ?? []
        guard identifiers.count <= 64,
            identifiers.allSatisfy({ !$0.isEmpty && !$0.contains("\n") }),
            Set(identifiers).count == identifiers.count
        else {
            throw VaultError.unexpectedData
        }
        let remaining = identifiers.filter { $0 != identifier.adsid }

        let previousActive: String?
        do {
            previousActive = try vault.readString(forKey: Self.activeKey)
        } catch VaultError.notFound {
            previousActive = nil
        }
        let nextActive: String?
        if previousActive == identifier.adsid {
            nextActive = remaining.reversed().first { raw in
                guard let candidate = try? AppleIDAccountIdentifier(adsid: raw) else { return false }
                return (try? load(for: candidate)) != nil
            }
        } else {
            nextActive = previousActive
        }

        let previousTeam: String?
        do {
            previousTeam = try vault.readString(forKey: teamKey)
        } catch VaultError.notFound {
            previousTeam = nil
        }

        do {
            if remaining.isEmpty {
                do {
                    try vault.delete(forKey: Self.indexKey)
                } catch VaultError.notFound {
                    // An absent index is already the desired state.
                }
            } else {
                try vault.store(string: remaining.joined(separator: "\n"), forKey: Self.indexKey)
            }

            if previousActive == identifier.adsid {
                if let nextActive {
                    try vault.store(string: nextActive, forKey: Self.activeKey)
                } else {
                    do {
                        try vault.delete(forKey: Self.activeKey)
                    } catch VaultError.notFound {
                        // An absent pointer is already the desired state.
                    }
                }
            }

            do {
                try vault.delete(forKey: teamKey)
            } catch VaultError.notFound {
                // No saved team selection is normal.
            }
            try vault.delete(forKey: sessionKey)
        } catch {
            // Restore the old session/index/pointer as one best-effort rollback.
            try? vault.store(previousSession, forKey: sessionKey)
            if let previousIndex {
                try? vault.store(string: previousIndex, forKey: Self.indexKey)
            } else {
                try? vault.delete(forKey: Self.indexKey)
            }
            if let previousActive {
                try? vault.store(string: previousActive, forKey: Self.activeKey)
            } else {
                try? vault.delete(forKey: Self.activeKey)
            }
            if let previousTeam {
                try? vault.store(string: previousTeam, forKey: teamKey)
            } else {
                try? vault.delete(forKey: teamKey)
            }
            throw error
        }
    }

    private static let activeKey = "appleid.native-session.active.v1"
    private static let indexKey = "appleid.native-session.index.v1"

    private static func teamKey(for identifier: AppleIDAccountIdentifier) -> String {
        let digest = CryptoKit.SHA256.hash(data: Data(("team:" + identifier.adsid).utf8))
        let suffix = digest.map { String(format: "%02x", $0) }.joined()
        return "appleid.native-team-selection.\(suffix)"
    }

    private static func key(for identifier: AppleIDAccountIdentifier) -> String {
        let digest = CryptoKit.SHA256.hash(data: Data(identifier.adsid.utf8))
        let suffix = digest.map { String(format: "%02x", $0) }.joined()
        return CertificateVaultKeys.appleNativeSession(suffix)
    }
}
