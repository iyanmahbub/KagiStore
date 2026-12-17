// Copyright (c) KagiStore. All rights reserved.

import Foundation
import Signing
import SigningModels
import Storage
import SwiftData

/// Runs the Auto Sign, Install After Signing, Delete After Signing and Delete After Installing rules.
extension AppContainer {
    /// Directories whose archives the app created itself. The cleanup rules never touch anything else,
    /// so a file the user picked from Files is safe even after it was imported.
    var automationOwnedArchiveDirectories: [URL] {
        [importedArchivesDirectory, signedArchivesDirectory, downloads.finishedDownloadsDirectory]
            .compactMap { $0 }
    }

    /// Removes only superseded, app-owned signed IPA files while leaving records and source archives intact.
    func pruneSupersededSignedArchives(in modelContext: ModelContext) {
        let defaults = UserDefaults.standard
        let policy = SignedArchiveRetentionPolicy(
            rawValue: defaults.string(forKey: SettingsStorageKeys.signedArchiveRetentionPolicy) ?? ""
        ) ?? .defaultPolicy
        guard policy != .keepAll else { return }
        let apps = (try? modelContext.fetch(FetchDescriptor<StoredLibraryApp>())) ?? []
        let pinnedIDs = Set(
            (defaults.string(forKey: "homePinnedAppIdentifiers") ?? "")
                .split(separator: ";")
                .map(String.init)
        )
        let hasActiveWork = activeWorkCount > 0
        let artifacts = apps.compactMap { app -> SignedArchiveRetentionArtifact? in
            guard app.originKind == "signed",
                  app.archiveURL != nil || app.archiveRelativePath != nil,
                  let archive = app.resolvedArchiveURL,
                  FileManager.default.fileExists(atPath: archive.path) else { return nil }
            return SignedArchiveRetentionArtifact(
                recordID: app.id,
                originKind: app.originKind,
                bundleIdentifier: app.bundleIdentifier,
                cloneSuffix: app.cloneSuffix,
                signedAt: app.signedAt,
                addedAt: app.addedAt,
                archiveURL: archive,
                isActiveOrPinned: pinnedIDs.contains("library|\(app.id.uuidString)"),
                isReferencedByActiveJob: hasActiveWork
            )
        }
        let candidates = SignedArchiveRetentionPlanner.recordsToPrune(from: artifacts, policy: policy)
        guard !candidates.isEmpty else { return }
        let candidateIDs = Set(candidates.map(\.recordID))
        var changed = false
        for app in apps where candidateIDs.contains(app.id) {
            guard let archive = app.resolvedArchiveURL,
                  !ArchiveCleanupPolicy.removable(
                    [archive],
                    within: [signedArchivesDirectory]
                  ).isEmpty else { continue }
            do {
                try FileManager.default.removeItem(at: archive)
                app.archiveURL = nil
                app.archiveRelativePath = nil
                changed = true
            } catch {
                continue
            }
        }
        if changed { try? modelContext.save() }
    }

    /// Applies the import-stage rules to an app that was just added to the Library.
    /// Returns a short message for the user, or `nil` when no rule had anything to do.
    func applyImportRules(to app: StoredLibraryApp, in modelContext: ModelContext) async -> String? {
        await backgroundSigningQueue.run { [self] in
            await applyImportRulesQueued(to: app, in: modelContext)
        }
    }

    private func applyImportRulesQueued(to app: StoredLibraryApp, in modelContext: ModelContext) async -> String? {
        let rules = SigningAutomationRules.stored()
        guard rules.autoSign,
              app.originKind != "signed",
              app.originKind != "guest",
              let sourceArchive = app.resolvedArchiveURL else { return nil }
        let apps = (try? modelContext.fetch(FetchDescriptor<StoredLibraryApp>())) ?? []
        guard !apps.contains(where: {
            $0.originKind == "signed" && $0.resolvedOriginalArchiveURL == sourceArchive
        }) else {
            return nil
        }
        let identities = await headlessSigningIdentities(in: modelContext)
        let context = SigningAutomationContext(
            hasSigningIdentity: !identities.isEmpty,
            isEncrypted: app.isFairPlayEncrypted
        )
        let plan = SigningAutomationPlanner.actions(after: .imported, rules: rules, context: context)
        guard plan.contains(.sign) else { return autoSignSkipMessage(for: app, context: context) }

        let activityID = beginSigningActivity(name: app.name)
        defer { endSigningActivity(activityID) }
        await logger.record(.signingStarted)
        let signed: (record: StoredLibraryApp, artifact: SignedArchiveArtifact)
        do {
            let signedOutcome = try await signNewImport(app, sourceArchive: sourceArchive, identities: identities)
            guard let outcome = signedOutcome else {
                return "Auto Sign could not use a saved signing identity for \(app.name)."
            }
            let record = insertSignedRecord(outcome, from: app, sourceArchive: sourceArchive, in: modelContext)
            try modelContext.save()
            await logger.record(.signingCompleted)
            signed = (record, outcome.artifact)
        } catch is CancellationError {
            return nil
        } catch {
            await logger.record(.signingFailed)
            AppHaptics.error()
            return "Auto Sign could not sign \(app.name): \(error.localizedDescription)"
        }
        return await finishAutoSign(
            signed.record,
            artifact: signed.artifact,
            sourceArchive: sourceArchive,
            in: modelContext
        )
    }

    /// Runs the rules that follow a saved signed archive and returns a note for each step that happened.
    ///
    /// An install failure is thrown so the caller can show it. A cleanup that cannot be done safely is skipped.
    @discardableResult
    func completeSigning(
        signed: StoredLibraryApp,
        artifact: SignedArchiveArtifact,
        sourceArchive: URL,
        installRequested: Bool,
        deleteUnsignedAfterSigning: Bool? = nil,
        in modelContext: ModelContext
    ) async throws -> [String] {
        var rules = SigningAutomationRules.stored()
        if let deleteUnsignedAfterSigning {
            rules.deleteAfterSigning = deleteUnsignedAfterSigning
        }
        let afterSigning = SigningAutomationPlanner.actions(after: .signed, rules: rules)
        var notes: [String] = []
        var verificationState: InstallVerificationState?
        var libraryChanged = false
        let automaticInstallRequested = afterSigning.contains(.install)
        let installWindow = AutomaticInstallWindow(
            isEnabled: UserDefaults.standard.bool(forKey: "automaticInstallWindowEnabled"),
            startHour: UserDefaults.standard.object(forKey: "automaticInstallWindowStartHour") as? Int ?? 23,
            endHour: UserDefaults.standard.object(forKey: "automaticInstallWindowEndHour") as? Int ?? 5
        )
        if automaticInstallRequested && !installRequested && !installWindow.contains(.now) {
            notes.append("Signed successfully. Automatic installation is deferred until its configured time window.")
        } else if installRequested || automaticInstallRequested {
            let route = try await installSignedIPA(
                at: artifact.signedIPAURL,
                bundleIdentifier: artifact.bundleIdentifier,
                displayName: artifact.displayName
            )
            switch route {
            case .afcPairingTunnel:
                verificationState = .confirmed
                notes.append("Installed on this device over the paired-device tunnel.")
            case .localHTTPS:
                verificationState = .unverified
            }
        }
        if afterSigning.contains(.deleteSourceArchive),
           discardSourceArchive(sourceArchive, signed: signed, in: modelContext) {
            libraryChanged = true
            notes.append("Removed the unsigned archive.")
        }
        let afterInstalling = SigningAutomationPlanner.actions(after: .installed, rules: rules)
        if signed.originKind == "signed",
           verificationState?.canDeleteSignedCopy == true,
           afterInstalling.contains(.deleteSignedArchive),
           discardSignedArchive(artifact.signedIPAURL, in: modelContext) {
            libraryChanged = true
            notes.append("Removed the signed archive.")
        }
        if verificationState == .unverified {
            notes.append(InstallVerificationState.unverified.userMessage)
        }
        if libraryChanged { await indexLibraryForSpotlight() }
        return notes
    }

    private func finishAutoSign(
        _ record: StoredLibraryApp,
        artifact: SignedArchiveArtifact,
        sourceArchive: URL,
        in modelContext: ModelContext
    ) async -> String {
        await indexLibraryForSpotlight()
        do {
            let notes = try await completeSigning(
                signed: record,
                artifact: artifact,
                sourceArchive: sourceArchive,
                installRequested: false,
                in: modelContext
            )
            AppHaptics.completion()
            return (["Auto Sign signed \(artifact.displayName)."] + notes).joined(separator: " ")
        } catch {
            AppHaptics.error()
            return "Auto Sign signed \(artifact.displayName), but the follow-up step failed: "
                + error.localizedDescription
        }
    }

    private func autoSignSkipMessage(for app: StoredLibraryApp, context: SigningAutomationContext) -> String? {
        if context.isEncrypted {
            return "Auto Sign skipped \(app.name) because its archive is FairPlay-encrypted and cannot be re-signed."
        }
        if !context.hasSigningIdentity {
            return "Auto Sign skipped \(app.name). Import a certificate or sign in with a Free Apple ID first."
        }
        return nil
    }

    /// Tries every usable certificate in order, then the Free Apple ID. A failure only stops the run
    /// when no other identity is left to try.
    private func signNewImport(
        _ app: StoredLibraryApp,
        sourceArchive: URL,
        identities: HeadlessSigningIdentities
    ) async throws -> HeadlessSigningOutcome? {
        var lastFailure: (any Error)?
        for certificate in identities.certificates {
            try Task.checkCancellation()
            var configuration = automaticSigningConfiguration(for: app)
            let defaults = UserDefaults.standard
            let hasBundleIDOverride = ["defaultBundleIDPrefix", "defaultBundleIDSuffix"].contains { key in
                !(defaults.string(forKey: key) ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .isEmpty
            }
            if !hasBundleIDOverride,
               let profileData = try? await vault.data(for: CertificateVaultKeys.provision(certificate.id)),
               let explicitIdentifier = try? MobileProvisionParser.explicitBundleIdentifier(from: profileData) {
                configuration.customBundleIdentifier = explicitIdentifier
                var slimming = configuration.slimmingOptions
                slimming.stripWatchApps = true
                configuration.slimmingOptions = slimming
            }
            configuration.selectedAppGroups = certificate.appGroups
                .filter(MobileProvisionParser.isValidAppGroupIdentifier)
            do {
                if let outcome = try await signHeadless(
                    archiveURL: sourceArchive,
                    certificate: certificate,
                    configuration: configuration
                ) {
                    return outcome
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                lastFailure = error
            }
        }
        guard let credentials = identities.credentials else {
            if let lastFailure { throw lastFailure }
            return nil
        }
        let configuration = automaticSigningConfiguration(for: app)
        return try await signHeadless(
            archiveURL: sourceArchive,
            credentials: credentials,
            configuration: configuration
        )
    }

    /// The Signing sheet's saved defaults, because no one is there to choose options.
    private func automaticSigningConfiguration(for app: StoredLibraryApp) -> SigningConfiguration {
        let defaults = UserDefaults.standard
        let affixCharacters = CharacterSet(charactersIn: ". ")
        let affixes = ["defaultBundleIDPrefix", "defaultBundleIDSuffix"].map {
            (defaults.string(forKey: $0) ?? "").trimmingCharacters(in: affixCharacters)
        }
        let bundleIdentifier = [affixes[0], app.bundleIdentifier, affixes[1]]
            .filter { !$0.isEmpty }
            .joined(separator: ".")
        return SigningConfiguration(
            customBundleIdentifier: bundleIdentifier,
            customDisplayName: app.name,
            customVersion: app.version,
            enableFilesAccess: defaults.bool(forKey: "defaultEnableFilesAccess"),
            enableLiquidGlassCompatibility: defaults.bool(forKey: "defaultLiquidGlassCompatibility"),
            slimmingOptions: IPASlimmingOptions(
                stripWatchApps: defaults.object(forKey: "defaultStripWatchApps") as? Bool ?? false,
                stripUnusedLocalizations: defaults.bool(forKey: "defaultStripUnusedLocalizations"),
                enablePPQProtection: defaults.bool(forKey: "ppqProtectionEnabled")
            ),
            removeUncoveredExtensions: defaults.string(forKey: "extensionSigningPolicy") == "removeUncovered"
        )
    }

    private func insertSignedRecord(
        _ outcome: HeadlessSigningOutcome,
        from app: StoredLibraryApp,
        sourceArchive: URL,
        in modelContext: ModelContext
    ) -> StoredLibraryApp {
        let record = StoredLibraryApp(
            name: outcome.artifact.displayName,
            bundleIdentifier: outcome.artifact.bundleIdentifier,
            version: outcome.artifact.version,
            sourceID: app.sourceID,
            buildNumber: outcome.artifact.buildNumber,
            originKind: "signed",
            archiveURL: outcome.artifact.signedIPAURL,
            originalArchiveURL: sourceArchive,
            minimumOSVersion: app.minimumOSVersion,
            signedCertificateID: outcome.certificateID,
            signingIdentityName: outcome.artifact.signingIdentityName,
            signedViaAppleID: outcome.artifact.signedViaAppleID,
            signedAt: .now,
            expirationDate: outcome.artifact.expirationDate,
            injectedTweakNames: outcome.artifact.injectedTweakNames
        )
        modelContext.insert(record)
        return record
    }

    /// Deletes an unsigned archive that the app owns and folds the signed result into the entry that used it,
    /// so the Library keeps one entry and a sheet that is still open never loses its model.
    private func discardSourceArchive(
        _ archive: URL,
        signed: StoredLibraryApp,
        in modelContext: ModelContext
    ) -> Bool {
        let target = archive.standardizedFileURL
        let apps = (try? modelContext.fetch(FetchDescriptor<StoredLibraryApp>())) ?? []
        // Re-signing a signed app uses its own archive as the source; that archive must stay.
        let isInUseBySignedApp = apps.contains {
            $0.id != signed.id && $0.originKind == "signed" && $0.resolvedArchiveURL?.standardizedFileURL == target
        }
        guard !isInUseBySignedApp,
              !ArchiveCleanupPolicy.removable([archive], within: automationOwnedArchiveDirectories).isEmpty else {
            return false
        }
        do {
            try FileManager.default.removeItem(at: archive)
        } catch {
            return false
        }
        signed.originalArchiveURL = nil
        signed.originalArchiveRelativePath = nil
        let unsigned = apps.filter {
            $0.id != signed.id && $0.originKind != "signed" && $0.resolvedArchiveURL?.standardizedFileURL == target
        }
        if let entry = unsigned.first {
            entry.adoptSignedResult(of: signed)
            modelContext.delete(signed)
        }
        for duplicate in unsigned.dropFirst() {
            modelContext.delete(duplicate)
        }
        try? modelContext.save()
        return true
    }

    /// Deletes a signed archive that the app owns. Library entries keep their signing details and expiry.
    private func discardSignedArchive(_ archive: URL, in modelContext: ModelContext) -> Bool {
        guard !ArchiveCleanupPolicy.removable([archive], within: automationOwnedArchiveDirectories).isEmpty else {
            return false
        }
        do {
            try FileManager.default.removeItem(at: archive)
        } catch {
            return false
        }
        let target = archive.standardizedFileURL
        let apps = (try? modelContext.fetch(FetchDescriptor<StoredLibraryApp>())) ?? []
        for app in apps where app.resolvedArchiveURL?.standardizedFileURL == target {
            app.archiveURL = nil
            app.archiveRelativePath = nil
        }
        try? modelContext.save()
        return true
    }
}
