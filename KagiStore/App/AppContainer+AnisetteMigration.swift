// Copyright (c) KagiStore. All rights reserved.

import Foundation
import Signing
import Storage
import SwiftData

extension AppContainer {
    /// Canonicalizes persisted built-in server URLs and their provisioning-record keys.
    func migratePersistedAnisetteEndpoints() {
        let context = persistence.container.mainContext
        guard let accounts = try? context.fetch(FetchDescriptor<StoredAppleIDAccount>()) else { return }
        var didChange = false
        for account in accounts {
            guard let migrated = AnisetteServerCatalog.canonicalServerURL(account.anisetteServerURL.absoluteString),
                  migrated != account.anisetteServerURL else { continue }
            account.anisetteServerURL = migrated
            didChange = true
        }
        if didChange { try? context.save() }

        let key = "anisetteCustomServerURL"
        if let stored = UserDefaults.standard.string(forKey: key), !stored.isEmpty {
            let migrated = AnisetteServerCatalog.migratedEndpoint(stored)
            if migrated != stored { UserDefaults.standard.set(migrated, forKey: key) }
        }
    }
}
