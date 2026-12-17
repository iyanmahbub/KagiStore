// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import KagiStoreMachO
import KagiStoreNetwork
import SigningModels
import Signing
import Storage
import SwiftData
import SwiftUI
import UIKit

private struct SigningExtensionScanResult: Sendable {
    let identifiers: [String]
    let iconData: Data?
}

/// Ends one UIKit background task exactly once, including expiration and normal completion races.
private final class SigningBackgroundTaskLease: @unchecked Sendable {
    private let lock = NSLock()
    private var identifier: UIBackgroundTaskIdentifier = .invalid

    func install(_ identifier: UIBackgroundTaskIdentifier) {
        lock.lock()
        self.identifier = identifier
        lock.unlock()
    }

    func end() {
        lock.lock()
        let identifier = self.identifier
        self.identifier = .invalid
        lock.unlock()
        guard identifier != .invalid else { return }
        Task { @MainActor in UIApplication.shared.endBackgroundTask(identifier) }
    }
}

extension SigningSheetView {
    @MainActor
    func adoptExplicitProfileAppIDAsDefault() async {
        let affixCharacters = CharacterSet(charactersIn: ". ")
        guard defaultBundleIDPrefix.trimmingCharacters(in: affixCharacters).isEmpty,
              defaultBundleIDSuffix.trimmingCharacters(in: affixCharacters).isEmpty,
              method == .certificate,
              let selectedCertificateID else {
            return
        }
        guard let profileData = try? await container.vault.data(
            for: CertificateVaultKeys.provision(selectedCertificateID)
        ) else { return }
        guard !Task.isCancelled else { return }
        let profileParseTask = Task.detached(priority: .utility) {
            try MobileProvisionParser.explicitBundleIdentifier(from: profileData)
        }
        let parsedIdentifier = try? await withTaskCancellationHandler {
            try await profileParseTask.value
        } onCancel: {
            profileParseTask.cancel()
        }
        guard let explicitIdentifier = parsedIdentifier,
              customBundleID == app.bundleIdentifier,
              !Task.isCancelled else {
            return
        }
        customBundleID = explicitIdentifier
    }

    var selectedRevocationGuardrail: RevocationGuardrail {
        RevocationGuardrail(persistedValue: revocationGuardrailRaw)
    }

    var revocationConfirmationMessage: String {
        let status = liveRevocationStatusForSigning ?? .unknown
        let details = RevokedCertificateSigningPolicy.warn.confirmationDetails(for: status)
        return "\(details) The certificate may be rejected by devices or services. "
            + "Continue only if you understand the risk."
    }

    func revocationStatusForSigning(_ status: RevocationStatus) -> RevocationStatus? {
        let currentStatus = liveRevocationStatusForSigning ?? status
        let policy = RevokedCertificateSigningPolicy(rawValue: selectedRevocationGuardrail.rawValue) ?? .warn
        guard case .revoked = currentStatus else { return currentStatus }
        if policy.decision(for: currentStatus, confirmed: confirmedRevokedSigning) == .proceed {
            Task {
                await container.diagnostics.record(
                    domain: .certificates,
                    operation: "revocation-policy",
                    stage: "revoked-signing-allowed",
                    severity: .warning,
                    errorCode: "OCSP:revoked",
                    humanSummary: "Signing with a revoked certificate was permitted by the selected policy.",
                    technicalDetail: currentStatus.displayTitle
                )
            }
            return nil
        }
        return currentStatus
    }

    var hasSelectedIdentity: Bool {
        switch method {
        case .certificate: selectedCertificateID != nil
        case .appleID: selectedAppleIDAccountID != nil
        }
    }

    var extensionProfileCandidates: [StoredCertificate] {
        guard let selectedCertificateID,
              let selectedTeam = certificates.first(where: { $0.id == selectedCertificateID })?.teamIdentifier else {
            return certificates
        }
        return certificates.filter { $0.teamIdentifier == selectedTeam }
    }

    @MainActor
    func loadAuthorizedAppGroups() async {
        SigningSheetPresentationTrace.record("profile-groups-start", appID: app.id)
        defer { SigningSheetPresentationTrace.record("profile-groups-end", appID: app.id) }
        manualAppGroupMessage = nil
        guard method == .certificate,
              let certificateID = selectedCertificateID,
              let profileData = try? await container.vault.data(
                  for: CertificateVaultKeys.provision(certificateID)
              ),
              !Task.isCancelled else {
            authorizedAppGroups = []
            selectedAppGroups = []
            profileLockedBundleIdentifier = nil
            hasUnauthorizedManualAppGroup = method == .certificate && !manualAppGroupInput.isEmpty
            return
        }
        let profileParseTask = Task.detached(priority: .utility) {
            (
                try MobileProvisionParser.authorizedAppGroups(from: profileData),
                try MobileProvisionParser.explicitBundleIdentifier(from: profileData)
            )
        }
        let parsedProfile = try? await withTaskCancellationHandler {
            try await profileParseTask.value
        } onCancel: {
            profileParseTask.cancel()
        }
        guard !Task.isCancelled, let (groups, explicitBundleIdentifier) = parsedProfile else {
            authorizedAppGroups = []
            selectedAppGroups = []
            profileLockedBundleIdentifier = nil
            hasUnauthorizedManualAppGroup = method == .certificate && !manualAppGroupInput.isEmpty
            return
        }
        if profileLockedBundleIdentifier != explicitBundleIdentifier,
           let previousLock = profileLockedBundleIdentifier,
           customBundleID == previousLock {
            customBundleID = app.bundleIdentifier
        }
        profileLockedBundleIdentifier = explicitBundleIdentifier
        if let explicitBundleIdentifier {
            customBundleID = explicitBundleIdentifier
            enableAppCloner = false
            enablePPQProtection = false
        }
        authorizedAppGroups = groups
        let typedGroup = manualAppGroupInput.trimmingCharacters(in: .whitespacesAndNewlines)
        hasUnauthorizedManualAppGroup = !typedGroup.isEmpty
            && (!MobileProvisionParser.isValidAppGroupIdentifier(typedGroup)
                || !MobileProvisionParser.isAppGroupIdentifierAuthorized(typedGroup, by: groups))
        let authorizedSelections = Set(groups.filter(MobileProvisionParser.isValidAppGroupIdentifier))
        selectedAppGroups = selectedAppGroups.isEmpty
            ? authorizedSelections
            : selectedAppGroups.intersection(authorizedSelections)
        let availableProfileIDs = Set(extensionProfileCandidates.map(\.id))
        selectedExtensionProfileIDs = selectedExtensionProfileIDs.reduce(into: [:]) { result, entry in
            if availableProfileIDs.contains(entry.value) {
                result[entry.key] = entry.value
            }
        }
    }

    @MainActor
    func loadExtensionIdentifiers() async {
        SigningSheetPresentationTrace.record("extension-scan-start", appID: app.id)
        defer { SigningSheetPresentationTrace.record("extension-scan-end", appID: app.id) }
        isLoadingExtensionIdentifiers = true
        defer { isLoadingExtensionIdentifiers = false }
        extensionProfileLoadError = nil
        guard let archiveURL = resolvedSigningArchiveURL else {
            embeddedExtensionIdentifiers = []
            signingArchiveIconData = nil
            return
        }
        do {
            let identifierTask = Task.detached(priority: .userInitiated) {
                let identifiers = try EmbeddedProvisioningProfileReader.extensionBundleIdentifiers(in: archiveURL)
                let iconData = SigningSheetAppHeader.loadArchiveIcon(at: archiveURL)
                return SigningExtensionScanResult(identifiers: identifiers, iconData: iconData)
            }
            let scan = try await withTaskCancellationHandler {
                try await identifierTask.value
            } onCancel: {
                identifierTask.cancel()
            }
            guard !Task.isCancelled else { return }
            embeddedExtensionIdentifiers = scan.identifiers
            signingArchiveIconData = scan.iconData
            if extensionProfileMode == "removeExtensions" {
                strippedExtensionIdentifiers = Set(scan.identifiers)
            }
            selectedExtensionProfileIDs = selectedExtensionProfileIDs.reduce(into: [:]) { filtered, entry in
                if scan.identifiers.contains(entry.key) {
                    filtered[entry.key] = entry.value
                }
            }
        } catch {
            guard !Task.isCancelled else { return }
            embeddedExtensionIdentifiers = []
            extensionProfileLoadError = error.localizedDescription
        }
    }

    @ViewBuilder
    var appGroupsSection: some View {
        if method == .certificate {
            AppGroupsSigningSection(
                authorizedPatterns: authorizedAppGroups,
                selectedGroups: $selectedAppGroups,
                hasUnauthorizedManualGroup: $hasUnauthorizedManualAppGroup
            )
        } else {
            Section {
                Text(
                    "Apple ID profiles are checked against the capabilities Apple issues for this app. "
                        + "No unauthorized group can be added through custom entitlements."
                )
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } header: {
                Text("App Groups")
            }
        }
    }

    var entitlementsSection: some View {
        EntitlementPresetSection(
            method: method,
            certificateID: selectedCertificateID,
            selectedAppGroups: selectedAppGroups,
            vault: container.vault,
            preset: $selectedEntitlementPreset,
            customXML: $customEntitlementsXML,
            errorMessage: $errorMessage
        )
    }

    @MainActor
    func runSigning(installAfterSign: Bool = false) async {
        if method == .appleID, let appleIDCooldownUntil, appleIDCooldownUntil > .now {
            errorMessage = "Apple ID signing is paused until \(appleIDCooldownUntil.formatted(date: .omitted, time: .shortened)). You can switch to an imported certificate."
            return
        }
        guard !hasUnauthorizedManualAppGroup else {
            errorMessage = "An App Group is not authorized by the selected profile. Remove it or select an authorized group before signing."
            return
        }
        guard !(diskSpaceStatusMessage?.hasPrefix("Not enough") ?? false) else {
            errorMessage = diskSpaceStatusMessage
            return
        }
        guard await shouldProceedWithRevocationPolicy() else { return }
        guard let sourceArchive = resolvedSigningArchiveURL else {
            errorMessage = "Source .ipa file could not be found in local storage."
            return
        }
        AppHaptics.buttonTap()
        isSigning = true
        hasSigningProgress = true
        retryInstallsAfterSigning = installAfterSign
        signingStartedAt = .now
        isPreflighting = true
        errorMessage = nil
        preflightErrorMessage = nil
        successfulSigningEngine = nil
        coreRevokedCurrentCertificate = false
        lastSignedArtifact = nil
        lastSignedRecord = nil
        let previousIdleTimerState = UIApplication.shared.isIdleTimerDisabled
        UIApplication.shared.isIdleTimerDisabled = true
        let backgroundTaskLease = SigningBackgroundTaskLease()
        let activeSigningOperation = signingOperation
        let backgroundTaskIdentifier = UIApplication.shared.beginBackgroundTask(
            withName: "KagiStore signing \(app.id.uuidString)",
            expirationHandler: {
                activeSigningOperation?.cancel()
                backgroundTaskLease.end()
            }
        )
        backgroundTaskLease.install(backgroundTaskIdentifier)
        let signingActivityID = container.beginSigningActivity(name: app.name)
        await container.diagnostics.record(
            domain: .library,
            operation: "signing-workflow",
            stage: "started",
            severity: .info,
            engineUsed: SigningEngineMode(persistedValue: preferredSigningEngine).rawValue,
            humanSummary: "Signing workflow started.",
            state: ["method": method == .appleID ? "apple-id" : "certificate"]
        )
        defer {
            isPreflighting = false
            isSigning = false
            confirmedRevokedSigning = false
            UIApplication.shared.isIdleTimerDisabled = previousIdleTimerState
            backgroundTaskLease.end()
            container.endSigningActivity(signingActivityID)
        }
        do {
            let signed = try await signAndPersist(sourceArchive: sourceArchive)
            lastSignedArtifact = signed.artifact
            lastSignedRecord = signed.record
            let followUpNotes = try await container.completeSigning(
                signed: signed.record,
                artifact: signed.artifact,
                sourceArchive: sourceArchive,
                installRequested: installAfterSign,
                deleteUnsignedAfterSigning: deleteUnsignedAfterSigning,
                in: modelContext
            )
            if installAfterSign {
                installTriggeredBundleIdentifier = signed.artifact.bundleIdentifier
                signingInfoMessage = followUpNotes.last ?? InstallVerificationState.unverified.userMessage
            }
            if stripsUnauthorizedExtensionsByPolicy, !embeddedExtensionIdentifiers.isEmpty {
                signingInfoMessage = "Extensions without a matching provisioning profile were removed automatically; "
                    + "extensions with matching profiles were retained."
            }
            await container.diagnostics.record(
                domain: .library,
                operation: "signing-workflow",
                stage: "completed",
                severity: .info,
                engineUsed: successfulSigningEngine?.rawValue ?? "unknown",
                humanSummary: "Signing completed and the artifact was saved."
            )
            AppHaptics.completion()
            if !installAfterSign { dismiss() }
        } catch is CancellationError {
            preflightErrorMessage = nil
            errorMessage = "Signing was cancelled. Temporary extension-profile staging was removed."
        } catch {
            if Task.isCancelled {
                preflightErrorMessage = nil
                errorMessage = "Signing was cancelled. Temporary extension-profile staging was removed."
            } else {
                await reportSigningFailure(error)
            }
        }
    }

    @MainActor
    private func shouldProceedWithRevocationPolicy() async -> Bool {
        guard method == .certificate,
              let selectedCertificateID,
              let certificate = certificates.first(where: { $0.id == selectedCertificateID }) else {
            liveRevocationStatusForSigning = nil
            return true
        }
        let p12 = try? await container.vault.data(for: CertificateVaultKeys.p12(selectedCertificateID))
        let passwordData = try? await container.vault.data(for: CertificateVaultKeys.password(selectedCertificateID))
        let provision = try? await container.vault.data(for: CertificateVaultKeys.provision(selectedCertificateID))
        let liveStatus: RevocationStatus
        if let p12, let passwordData {
            let checker = container.ocspChecker
            let password = String(data: passwordData, encoding: .utf8) ?? ""
            let statusTask = Task.detached(priority: .utility) {
                await checker.checkPKCS12(data: p12, password: password, mobileProvisionData: provision)
            }
            liveStatus = await withTaskCancellationHandler {
                await statusTask.value
            } onCancel: {
                statusTask.cancel()
            }
        } else {
            liveStatus = certificate.revocationStatus
        }
        liveRevocationStatusForSigning = liveStatus
        guard case .revoked = liveStatus else { return true }
        let policy = RevokedCertificateSigningPolicy(rawValue: selectedRevocationGuardrail.rawValue) ?? .warn
        let decision = policy.decision(for: liveStatus, confirmed: confirmedRevokedSigning)
        if decision == .blocked {
            AppHaptics.error()
            errorMessage = "Signing is blocked because this certificate has been revoked."
            return false
        }
        if decision == .confirmationRequired {
            showingRevocationConfirmation = true
            return false
        }
        return true
    }

    @MainActor
    private func signAndPersist(
        sourceArchive: URL
    ) async throws -> (artifact: SignedArchiveArtifact, record: StoredLibraryApp) {
        var profileHasExplicitAppID = false
        if method == .certificate, let selectedCertificateID,
           let profileData = try await container.vault.data(
            for: CertificateVaultKeys.provision(selectedCertificateID)
           ) {
            let profileParseTask = Task.detached(priority: .utility) {
                try MobileProvisionParser.explicitBundleIdentifier(from: profileData)
            }
            let explicitIdentifier = try? await withTaskCancellationHandler {
                try await profileParseTask.value
            } onCancel: {
                profileParseTask.cancel()
            }
            if let explicitIdentifier {
                profileHasExplicitAppID = true
                profileLockedBundleIdentifier = explicitIdentifier
                customBundleID = explicitIdentifier
                enableAppCloner = false
                enablePPQProtection = false
            } else {
                profileLockedBundleIdentifier = nil
            }
        }
        let staged = try await stageExtensionProfiles()
        defer { removeStagedExtensionProfiles(staged) }
        var configuration = makeConfiguration()
        if (method == .appleID && staged.assignments.isEmpty) || profileHasExplicitAppID {
            var slimming = configuration.slimmingOptions
            slimming.stripWatchApps = true
            configuration.slimmingOptions = slimming
        }
        configuration.extensionProfiles = staged.assignments
        configuration.strippedExtensionIdentifiers = strippedExtensionIdentifiers.sorted()
        configuration.removeUncoveredExtensions = removeUncoveredExtensions
        stripsUnauthorizedExtensionsByPolicy = configuration.removeUncoveredExtensions
        let report = try await inspectSigningPlan(
            configuration: configuration,
            stagedAssignments: staged
        )
        preflightReport = report
        if let blockingIssue = report.issues.first(where: { $0.severity == .error }) {
            throw KagiError.invalidInput(blockingIssue.message)
        }
        var outcome = try await performSignature(
            sourceArchive: sourceArchive,
            configuration: configuration
        )
        if Task.isCancelled {
            let removable = ArchiveCleanupPolicy.removable(
                [outcome.artifact.signedIPAURL],
                within: [container.signedArchivesDirectory]
            )
            if let fileURL = removable.first {
                try? await Task.detached(priority: .utility) {
                    try FileManager.default.removeItem(at: fileURL)
                }.value
            }
            throw CancellationError()
        }
        let artifactToRename = outcome.artifact
        let renameTask = Task.detached(priority: .utility) {
            try renameSignedArtifact(artifactToRename)
        }
        outcome.artifact = try await withTaskCancellationHandler {
            try await renameTask.value
        } onCancel: {
            renameTask.cancel()
        }
        if outcome.artifact.signedViaAppleID {
            await refreshAppleIDUsageIfNeeded()
        }
        let record = try await persistSignedApp(
            outcome,
            sourceArchive: sourceArchive,
            configuration: configuration
        )
        return (outcome.artifact, record)
    }

    @MainActor
    func reportSigningFailure(_ error: any Error) async {
        if method == .appleID,
           let statusError = error as? any HTTPStatusCodeProviding,
           statusError.httpStatusCode == 503 {
            appleIDCooldownUntil = Date().addingTimeInterval(10 * 60)
        }
        let mapped = InstallErrorMapper.map(error)
        let message = mapped.category == .other
            ? error.localizedDescription
            : "\(mapped.title). \(mapped.reason) Next step: \(mapped.nextStep) Raw code: \(mapped.rawCode)"
        diagnosticEventID = await container.diagnostics.record(
            domain: .library,
            operation: "signing-workflow",
            stage: "failed",
            severity: .error,
            engineUsed: SigningEngineMode(persistedValue: preferredSigningEngine).rawValue,
            errorCode: mapped.rawCode,
            humanSummary: mapped.category == .other ? "Signing workflow failed." : mapped.title,
            technicalDetail: message
        )
        AppHaptics.error()
        preflightErrorMessage = message
        errorMessage = message
    }

    private func refreshAppleIDUsageIfNeeded() async {
        guard let accountID = selectedAppleIDAccountID,
              let account = appleIDAccounts.first(where: { $0.id == accountID }) else { return }
        _ = try? await AppleIDUsageRefresher.refresh(
            account: account,
            container: container,
            modelContext: modelContext
        )
    }

    private func persistSignedApp(
        _ outcome: (artifact: SignedArchiveArtifact, certificateID: UUID?),
        sourceArchive: URL,
        configuration: SigningConfiguration
    ) async throws -> StoredLibraryApp {
        let signedRecord = StoredLibraryApp(
            name: outcome.artifact.displayName,
            bundleIdentifier: outcome.artifact.bundleIdentifier,
            version: outcome.artifact.version,
            sourceID: app.sourceID,
            buildNumber: outcome.artifact.buildNumber,
            originKind: "signed",
            archiveURL: outcome.artifact.signedIPAURL,
            originalArchiveURL: sourceArchive,
            minimumOSVersion: app.minimumOSVersion,
            isFairPlayEncrypted: false,
            signedCertificateID: outcome.certificateID,
            signingIdentityName: outcome.artifact.signingIdentityName,
            signedViaAppleID: outcome.artifact.signedViaAppleID,
            signedAt: .now,
            expirationDate: outcome.artifact.expirationDate,
            injectedTweakNames: outcome.artifact.injectedTweakNames,
            customEntitlementsXML: configuration.customEntitlementsXML,
            cloneSuffix: enableAppCloner ? cloneSuffix : app.cloneSuffix
        )
        modelContext.insert(signedRecord)
        do {
            try modelContext.save()
            await container.diagnostics.record(
                domain: .database,
                operation: "persist-signed-app",
                stage: "completed",
                severity: .info,
                humanSummary: "Signed application record saved."
            )
        } catch {
            let nsError = error as NSError
            await container.diagnostics.record(
                domain: .database,
                operation: "persist-signed-app",
                stage: "failed",
                severity: .error,
                errorCode: "\(nsError.domain):\(nsError.code)",
                humanSummary: "Signed application record could not be saved.",
                technicalDetail: error.localizedDescription
            )
            throw error
        }
        await container.indexLibraryForSpotlight()
        return signedRecord
    }

    /// Snapshots the sheet's options into the value type the signers consume.
    func makeConfiguration() -> SigningConfiguration {
        let chosenTweaks = tweaks
            .filter { selectedTweakIDs.contains($0.id) }
            .filter { enableElleKitForSigning || !$0.requiresSubstrateLoader }
            .map { TweakItem(id: $0.id, name: $0.name, fileURL: $0.fileURL, isEnabled: true) }
        let slimOptions = IPASlimmingOptions(
            stripWatchApps: stripWatchApps,
            stripUnusedLocalizations: stripUnusedLocalizations,
            retainedLocalizations: ["Base", "en"],
            cloneSuffix: profileLockedBundleIdentifier == nil && enableAppCloner ? cloneSuffix : nil,
            enablePPQProtection: profileLockedBundleIdentifier == nil && enablePPQProtection
        )
        let entitlements = customEntitlementsXML
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let minimumOS = patchMinimumOS && RuntimePatchSigningSection.isValidMinimumOS(minimumOSVersion)
            ? minimumOSVersion.trimmingCharacters(in: .whitespacesAndNewlines)
            : nil
        let trimmedBundleID = customBundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        let affixCharacters = CharacterSet(charactersIn: ". ")
        let defaultBundleID = [
            defaultBundleIDPrefix.trimmingCharacters(in: affixCharacters),
            app.bundleIdentifier,
            defaultBundleIDSuffix.trimmingCharacters(in: affixCharacters)
        ].filter { !$0.isEmpty }.joined(separator: ".")
        let hasSavedBundleIDAffixes = defaultBundleID != app.bundleIdentifier
        let configuredBundleID: String? = trimmedBundleID.isEmpty
            || (!hasSavedBundleIDAffixes && trimmedBundleID == app.bundleIdentifier)
            ? nil
            : trimmedBundleID
        return SigningConfiguration(
            customBundleIdentifier: configuredBundleID,
            customDisplayName: customDisplayName,
            customVersion: customVersion,
            customIconPNGData: customIconPNGData,
            customEntitlementsXML: entitlements.isEmpty ? nil : customEntitlementsXML,
            selectedAppGroups: method == .certificate ? selectedAppGroups.sorted() : nil,
            appearanceOverride: appearanceOverride,
            enableFilesAccess: enableFilesAccess,
            enableLiquidGlassCompatibility: enableLiquidGlassCompat,
            minimumOSVersionOverride: minimumOS,
            slimmingOptions: slimOptions,
            strippedExtensionIdentifiers: strippedExtensionIdentifiers.sorted(),
            tweaks: chosenTweaks
        )
    }

}

private func renameSignedArtifact(_ artifact: SignedArchiveArtifact) throws -> SignedArchiveArtifact {
    let invalid = CharacterSet(charactersIn: "/\\\\:?%*|\"<>\0")
    let cleanName = artifact.displayName
        .components(separatedBy: invalid)
        .filter { !$0.isEmpty }
        .joined(separator: "-")
        .trimmingCharacters(in: .whitespacesAndNewlines)
    let cleanVersion = artifact.version
        .components(separatedBy: invalid)
        .filter { !$0.isEmpty }
        .joined(separator: "-")
        .trimmingCharacters(in: .whitespacesAndNewlines)
    let stem = [cleanName.isEmpty ? "Signed App" : cleanName, cleanVersion]
        .filter { !$0.isEmpty }
        .joined(separator: " ")
    let source = artifact.signedIPAURL
    var destination = source.deletingLastPathComponent().appendingPathComponent("\(stem).ipa")
    let fileManager = FileManager.default
    var suffix = 2
    while fileManager.fileExists(atPath: destination.path)
        && destination.standardizedFileURL != source.standardizedFileURL {
        destination = source.deletingLastPathComponent().appendingPathComponent("\(stem) (\(suffix)).ipa")
        suffix += 1
    }
    if destination.standardizedFileURL != source.standardizedFileURL {
        try fileManager.moveItem(at: source, to: destination)
    }
    var renamed = artifact
    renamed.signedIPAURL = destination
    return renamed
}
