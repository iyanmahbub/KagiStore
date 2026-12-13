// Copyright (c) KagiStore. All rights reserved.

import Foundation

/// Decrypted backup data kept in memory while a user chooses which categories to restore.
public struct VaultBackupDecodedContents: Sendable, Equatable {
    public let secrets: [String: Data]
    public let additionalEntries: [String: Data]

    public init(secrets: [String: Data], additionalEntries: [String: Data]) {
        self.secrets = secrets
        self.additionalEntries = additionalEntries
    }
}

/// Decrypted, optional application metadata returned alongside restored Keychain entries.
public struct VaultBackupRestoreResult: Sendable, Equatable {
    public let restoredSecretCount: Int
    public let additionalEntries: [String: Data]

    public init(restoredSecretCount: Int, additionalEntries: [String: Data]) {
        self.restoredSecretCount = restoredSecretCount
        self.additionalEntries = additionalEntries
    }
}
