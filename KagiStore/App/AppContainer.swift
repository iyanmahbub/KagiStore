// Copyright (c) KagiStore. All rights reserved.

import Foundation
import Observation
import CoreInfrastructure

/// Owns application-scoped dependencies.
@MainActor @Observable
final class AppContainer {
    let persistence: PersistenceController
    let vault: KeychainVault
    let logger: KagiLogger
    let tabs: TabRouter
    let downloads: DownloadManager

    init(persistence: PersistenceController, vault: KeychainVault = KeychainVault(), tabs: TabRouter = TabRouter()) {
        self.persistence = persistence
        self.vault = vault
        self.tabs = tabs
        self.downloads = DownloadManager()
        self.logger = KagiLogger(subsystem: Bundle.main.bundleIdentifier ?? "app.diagnostics")
    }
}
