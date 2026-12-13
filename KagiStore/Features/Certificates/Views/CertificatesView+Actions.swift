// Copyright (c) KagiStore. All rights reserved.

import Signing
import Storage
import SwiftData
import SwiftUI

extension CertificatesView {
    @MainActor
    func deleteAppleIDAccount(_ account: StoredAppleIDAccount) {
        let accountID = account.id
        modelContext.delete(account)
        try? modelContext.save()
        Task {
            try? await container.vault.delete(CertificateVaultKeys.appleIDCredentials(accountID))
        }
    }
}
