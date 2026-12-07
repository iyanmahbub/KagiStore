// Copyright (c) KagiStore. All rights reserved.

import CoreDomain
import CoreInfrastructure
import Foundation
import Observation
import SigningEngine
import TweakEngine

/// Owns application-scoped dependencies.
@MainActor @Observable
final class AppContainer {
    let persistence: PersistenceController
    let vault: KeychainVault
    let logger: KagiLogger
    let tabs: TabRouter
    let downloads: DownloadManager
    let configuration: AppConfiguration
    let ocspChecker: OCSPRevocationChecker
    let udidMatcher: UDIDMatcher
    let preSignValidator: PreSignValidator
    let ipaSlimmer: IPASlimmer
    let certificateSigner: CertificateSigningService
    let appleIDSigner: AppleIDSigningService
    let tweakService: TweakLibraryService
    let tweakInspector: TweakDependencyInspector
    let ipaTweakExtractor: IPATweakExtractor

    init(
        persistence: PersistenceController,
        vault: KeychainVault = KeychainVault(),
        tabs: TabRouter = TabRouter(),
        configuration: AppConfiguration = AppConfiguration()
    ) {
        self.persistence = persistence
        self.vault = vault
        self.tabs = tabs
        self.configuration = configuration
        self.downloads = DownloadManager()
        self.logger = KagiLogger(subsystem: Bundle.main.bundleIdentifier ?? "app.diagnostics")
        self.ocspChecker = OCSPRevocationChecker()
        self.udidMatcher = UDIDMatcher()
        self.preSignValidator = PreSignValidator()
        self.ipaSlimmer = IPASlimmer()
        self.tweakInspector = TweakDependencyInspector()
        self.tweakService = TweakLibraryService(inspector: self.tweakInspector)
        self.ipaTweakExtractor = IPATweakExtractor(inspector: self.tweakInspector)
        self.certificateSigner = CertificateSigningService(
            preSignValidator: self.preSignValidator,
            ipaSlimmer: self.ipaSlimmer,
            tweakService: self.tweakService
        )
        self.appleIDSigner = AppleIDSigningService(certificateSigner: self.certificateSigner)
    }

    var tweakVaultDirectory: URL {
        let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("TweakVault", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    var signedArchivesDirectory: URL {
        let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("SignedIPAs", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    var importedArchivesDirectory: URL {
        let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("ImportedIPAs", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}
