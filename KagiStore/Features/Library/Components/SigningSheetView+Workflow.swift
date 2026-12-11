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
    var selectedRevocationGuardrail: RevocationGuardrail {
        RevocationGuardrail(persistedValue: revocationGuardrailRaw)
    }

    func revocationStatusForSigning(_ status: RevocationStatus) -> RevocationStatus? {
        switch selectedRevocationGuardrail {
        case .allow:
            nil
        case .warnBeforeSigning where confirmedRevokedSigning:
            nil
        case .blockSigning, .warnBeforeSigning:
            status
        }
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
        guard let archiveURL = app.originalArchiveURL ?? app.archiveURL else {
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
            Section("App Groups") {
                Text(
                    "Apple ID profiles are checked against the capabilities Apple issues for this app. "
                        + "No unauthorized group can be added through custom entitlements."
                )
                    .font(.footnote)
                    .foregroundStyle(.secondary)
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
        guard shouldProceedWithRevocationPolicy() else { return }
        guard let sourceArchive = app.originalArchiveURL ?? app.archiveURL else {
            errorMessage = "Source .ipa file could not be found in local storage."
            return
        }
        AppHaptics.buttonTap()
        isSigning = true
        hasSigningProgress = true
        signingStartedAt = .now
        isPreflighting = true
        errorMessage = nil
        preflightErrorMessage = nil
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
            let artifact = try await signAndPersist(sourceArchive: sourceArchive)
            if installAfterSign {
                try await installSignedArtifact(artifact)
            }
            await container.diagnostics.record(
                domain: .library,
                operation: "signing-workflow",
                stage: "completed",
                severity: .info,
                engineUsed: artifact.signedViaAppleID ? "Native" : "Standard",
                humanSummary: "Signing completed and the artifact was saved."
            )
            AppHaptics.completion()
            dismiss()
        } catch {
            await reportSigningFailure(error)
        }
    }

    private func installSignedArtifact(_ artifact: SignedArchiveArtifact) async throws {
        guard let pairingRecord = try await container.pairingFileStore.latestRecord() else {
            throw KagiError.unavailable(
                "The signed IPA was saved. Classic Lockdown pairing (.plist/.mobiledevicepairing) over 10.7.0.1 "
                    + "is Supported; iOS 17.4+ Remote Pairing (RPPairing/CDTunnel) is Not Yet Supported (Planned). "
                    + "Import a classic pairing record before using Express Sign & Install."
            )
        }
        let installer = AFCTunnelInstaller(transport: AFCDeviceTransport())
        try await installer.installIPA(
            at: artifact.signedIPAURL,
            pairingData: pairingRecord.data,
            bundleIdentifier: artifact.bundleIdentifier
        )
    }

    @MainActor
    private func shouldProceedWithRevocationPolicy() -> Bool {
        guard method == .certificate,
              let selectedCertificateID,
              let certificate = certificates.first(where: { $0.id == selectedCertificateID }),
              case .revoked = certificate.revocationStatus else {
            return true
        }
        switch selectedRevocationGuardrail {
        case .blockSigning:
            AppHaptics.error()
            errorMessage = "Signing is blocked because this certificate has been revoked."
            return false
        case .warnBeforeSigning where !confirmedRevokedSigning:
            showingRevocationConfirmation = true
            return false
        case .warnBeforeSigning, .allow:
            return true
        }
    }

    @MainActor
    private func signAndPersist(sourceArchive: URL) async throws -> SignedArchiveArtifact {
        let staged = try await stageExtensionProfiles()
        defer { removeStagedExtensionProfiles(staged) }
        var configuration = makeConfiguration()
        configuration.extensionProfiles = staged.assignments
        configuration.strippedExtensionIdentifiers = strippedExtensionIdentifiers.sorted()
        configuration.removeUncoveredExtensions = method == .appleID || removeUncoveredExtensions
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
        try await persistSignedApp(
            outcome,
            sourceArchive: sourceArchive,
            configuration: configuration
        )
        return outcome.artifact
    }

    @MainActor
    private func reportSigningFailure(_ error: any Error) async {
        let nsError = error as NSError
        diagnosticEventID = await container.diagnostics.record(
            domain: .library,
            operation: "signing-workflow",
            stage: "failed",
            severity: .error,
            engineUsed: SigningEngineMode(persistedValue: preferredSigningEngine).rawValue,
            errorCode: "\(nsError.domain):\(nsError.code)",
            humanSummary: "Signing workflow failed.",
            technicalDetail: error.localizedDescription
        )
        AppHaptics.error()
        preflightErrorMessage = error.localizedDescription
        errorMessage = error.localizedDescription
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
    ) async throws {
        let signedRecord = StoredLibraryApp(
            name: outcome.artifact.displayName,
            bundleIdentifier: outcome.artifact.bundleIdentifier,
            version: outcome.artifact.version,
            sourceID: app.sourceID,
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
        return SigningConfiguration(
            customBundleIdentifier: customBundleID,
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
