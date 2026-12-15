// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import KagiStoreMachO
import KagiStoreNetwork
import Signing
import Storage
import SwiftData
import SwiftUI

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
        ),
        let explicitIdentifier = try? MobileProvisionParser.explicitBundleIdentifier(from: profileData),
        customBundleID == app.bundleIdentifier else {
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
        guard method == .certificate,
              let certificateID = selectedCertificateID,
              let profileData = try? await container.vault.data(
                  for: CertificateVaultKeys.provision(certificateID)
              ),
              let groups = try? MobileProvisionParser.authorizedAppGroups(from: profileData) else {
            authorizedAppGroups = []
            selectedAppGroups = []
            return
        }
        authorizedAppGroups = groups
        selectedAppGroups = Set(groups.filter(MobileProvisionParser.isValidAppGroupIdentifier))
        let availableProfileIDs = Set(extensionProfileCandidates.map(\.id))
        selectedExtensionProfileIDs = selectedExtensionProfileIDs.reduce(into: [:]) { result, entry in
            if availableProfileIDs.contains(entry.value) {
                result[entry.key] = entry.value
            }
        }
    }

    @MainActor
    func loadExtensionIdentifiers() async {
        guard let archiveURL = app.resolveArchiveURL(for: app.originalArchiveURL)
            ?? app.resolvedArchiveURL else {
            embeddedExtensionIdentifiers = []
            return
        }
        isLoadingExtensionIdentifiers = true
        extensionProfileLoadError = nil
        defer { isLoadingExtensionIdentifiers = false }
        do {
            let identifiers = try await Task.detached(priority: .userInitiated) {
                try EmbeddedProvisioningProfileReader.extensionBundleIdentifiers(in: archiveURL)
            }.value
            guard !Task.isCancelled else { return }
            embeddedExtensionIdentifiers = identifiers
            selectedExtensionProfileIDs = selectedExtensionProfileIDs.reduce(into: [:]) { result, entry in
                if identifiers.contains(entry.key) {
                    result[entry.key] = entry.value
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
                selectedGroups: $selectedAppGroups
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

    @ViewBuilder
    var extensionProfilesSection: some View {
        if method == .certificate {
            ExtensionProfilesSigningSection(
                identifiers: embeddedExtensionIdentifiers,
                candidates: extensionProfileCandidates,
                isLoading: isLoadingExtensionIdentifiers,
                loadError: extensionProfileLoadError,
                selectedProfileIDs: $selectedExtensionProfileIDs,
                strippedExtensionIdentifiers: $strippedExtensionIdentifiers,
                removeUncoveredExtensions: $removeUncoveredExtensions
            )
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
        guard await shouldProceedWithRevocationPolicy() else { return }
        guard let sourceArchive = app.resolveArchiveURL(for: app.originalArchiveURL)
            ?? app.resolvedArchiveURL else {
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
            container.endSigningActivity(signingActivityID)
        }
        do {
            let signed = try await signAndPersist(sourceArchive: sourceArchive)
            let followUpNotes = try await container.completeSigning(
                signed: signed.record,
                artifact: signed.artifact,
                sourceArchive: sourceArchive,
                installRequested: installAfterSign,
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
        } catch {
            await reportSigningFailure(error)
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
            liveStatus = await container.ocspChecker.checkPKCS12(
                data: p12,
                password: String(data: passwordData, encoding: .utf8) ?? "",
                mobileProvisionData: provision
            )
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
        let staged = try await stageExtensionProfiles()
        defer { removeStagedExtensionProfiles(staged) }
        var configuration = makeConfiguration()
        var profileHasExplicitAppID = false
        if method == .certificate,
           let selectedCertificateID,
           let profileData = try await container.vault.data(
            for: CertificateVaultKeys.provision(selectedCertificateID)
           ),
           let explicitIdentifier = try? MobileProvisionParser.explicitBundleIdentifier(from: profileData) {
            profileHasExplicitAppID = true
            if configuration.customBundleIdentifier == nil {
                configuration.customBundleIdentifier = explicitIdentifier
            }
        }
        if (method == .appleID && staged.assignments.isEmpty) || profileHasExplicitAppID {
            var slimming = configuration.slimmingOptions
            slimming.stripWatchApps = true
            configuration.slimmingOptions = slimming
        }
        stripsUnauthorizedExtensionsByPolicy = method == .appleID || profileHasExplicitAppID
        configuration.extensionProfiles = staged.assignments
        configuration.strippedExtensionIdentifiers = strippedExtensionIdentifiers.sorted()
        configuration.removeUncoveredExtensions = method == .appleID
            || profileHasExplicitAppID
            || removeUncoveredExtensions
        let report = try await inspectSigningPlan(
            configuration: configuration,
            stagedAssignments: staged
        )
        preflightReport = report
        if let blockingIssue = report.issues.first(where: { $0.severity == .error }) {
            throw KagiError.invalidInput(blockingIssue.message)
        }
        let outcome = try await performSignature(
            sourceArchive: sourceArchive,
            configuration: configuration
        )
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
    private func reportSigningFailure(_ error: any Error) async {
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
            cloneSuffix: enableAppCloner ? cloneSuffix : nil,
            enablePPQProtection: enablePPQProtection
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
