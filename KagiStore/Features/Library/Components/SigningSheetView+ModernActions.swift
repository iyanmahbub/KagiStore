// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import KagiStoreNetwork
import Signing
import Storage
import SwiftData
import SwiftUI
import UIKit

private struct SigningSheetDraft: Codable, Equatable {
    var method: String
    var certificateID: UUID?
    var appleIDAccountID: UUID?
    var displayName: String
    var bundleIdentifier: String
    var version: String
    var iconData: Data?
    var cloneEnabled: Bool
    var cloneSuffix: String
    var selectedAppGroups: Set<String>
    var extensionProfiles: [String: UUID]
    var strippedExtensions: Set<String>
    var removeUncoveredExtensions: Bool
    var extensionProfileMode: String
    var tweakIDs: Set<UUID>
    var customEntitlements: String
    var entitlementPreset: String
    var engine: String
    var installAfterSigning: Bool
    var deleteUnsignedAfterSigning: Bool
}

extension SigningSheetView {
    var signingDraftData: Data {
        let draft = SigningSheetDraft(
            method: method.rawValue,
            certificateID: selectedCertificateID,
            appleIDAccountID: selectedAppleIDAccountID,
            displayName: customDisplayName,
            bundleIdentifier: customBundleID,
            version: customVersion,
            iconData: customIconPNGData,
            cloneEnabled: enableAppCloner,
            cloneSuffix: cloneSuffix,
            selectedAppGroups: selectedAppGroups,
            extensionProfiles: selectedExtensionProfileIDs,
            strippedExtensions: strippedExtensionIdentifiers,
            removeUncoveredExtensions: removeUncoveredExtensions,
            extensionProfileMode: extensionProfileMode,
            tweakIDs: selectedTweakIDs,
            customEntitlements: customEntitlementsXML,
            entitlementPreset: selectedEntitlementPreset.rawValue,
            engine: preferredSigningEngine,
            installAfterSigning: installAfterSigning,
            deleteUnsignedAfterSigning: deleteUnsignedAfterSigning
        )
        return (try? JSONEncoder().encode(draft)) ?? Data()
    }

    func persistSigningDraft() {
        guard !isRestoringSigningDraft, !signingDraftData.isEmpty else { return }
        UserDefaults.standard.set(signingDraftData, forKey: "signingSheetDraft.\(app.bundleIdentifier.lowercased())")
    }

    func restoreSigningDraft() {
        isRestoringSigningDraft = true
        defer { isRestoringSigningDraft = false }
        guard let data = UserDefaults.standard.data(forKey: "signingSheetDraft.\(app.bundleIdentifier.lowercased())"),
              let draft = try? JSONDecoder().decode(SigningSheetDraft.self, from: data) else { return }
        customDisplayName = draft.displayName
        customBundleID = draft.bundleIdentifier
        customVersion = draft.version
        customIconPNGData = draft.iconData
        enableAppCloner = draft.cloneEnabled
        cloneSuffix = draft.cloneSuffix
        selectedAppGroups = draft.selectedAppGroups
        selectedExtensionProfileIDs = draft.extensionProfiles
        strippedExtensionIdentifiers = draft.strippedExtensions
        removeUncoveredExtensions = draft.removeUncoveredExtensions
        extensionProfileMode = draft.extensionProfileMode
        selectedTweakIDs = draft.tweakIDs
        customEntitlementsXML = draft.customEntitlements
        selectedEntitlementPreset = SigningEntitlementPreset(rawValue: draft.entitlementPreset) ?? .profileDefaults
        preferredSigningEngine = SigningEngineMode(persistedValue: draft.engine).rawValue
        installAfterSigning = draft.installAfterSigning
        deleteUnsignedAfterSigning = draft.deleteUnsignedAfterSigning
        if let rawMethod = SigningMethod(rawValue: draft.method) {
            method = rawMethod
            if rawMethod == .certificate, let id = draft.certificateID, certificates.contains(where: { $0.id == id }) {
                selectedCertificateID = id
            } else if rawMethod == .appleID, let id = draft.appleIDAccountID, appleIDAccounts.contains(where: { $0.id == id }) {
                selectedAppleIDAccountID = id
            }
        }
    }

    var entitlementTeamPrefixPreview: String? {
        guard method == .certificate,
              let id = selectedCertificateID,
              let team = certificates.first(where: { $0.id == id })?.teamIdentifier,
              !team.isEmpty else { return nil }
        let bundle = customBundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !bundle.isEmpty else { return nil }
        return "application-identifier: \(team).\(bundle)\nkeychain-access-groups: \(team).\(bundle)"
    }

    var healthyAlternateCertificate: StoredCertificate? {
        certificates.first {
            $0.id != selectedCertificateID
                && $0.revocationStatus == .valid
                && ($0.expirationDate ?? .distantFuture) > .now
        }
    }

    var offlineSigningCertificate: StoredCertificate? {
        certificates.first {
            !$0.isAppleIDGenerated
                && $0.revocationStatus.isUsableForSigning
                && ($0.expirationDate ?? .distantFuture) > .now
        }
    }

    var selectedCertificateIsRevoked: Bool {
        guard let status = liveRevocationStatusForCard
            ?? certificates.first(where: { $0.id == selectedCertificateID })?.revocationStatus else { return false }
        if case .revoked = status { return true }
        return false
    }

    var diskSpaceStatusMessage: String? {
        guard let archive = app.resolveArchiveURL(for: app.originalArchiveURL) ?? app.resolvedArchiveURL,
              let size = try? archive.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              size > 0,
              let attributes = try? FileManager.default.attributesOfFileSystem(forPath: NSHomeDirectory()),
              let free = attributes[.systemFreeSize] as? NSNumber else {
            return nil
        }
        let required = Double(size) * 2.5
        let available = Double(free.int64Value)
        let availableText = ByteCountFormatter.string(fromByteCount: free.int64Value, countStyle: .file)
        guard available >= required else {
            return "Not enough free space for a safe signing workspace (\(availableText) available; about \(ByteCountFormatter.string(fromByteCount: Int64(required), countStyle: .file)) recommended)."
        }
        return "Free space: \(availableText) · safe workspace estimate met."
    }

    var redactedSigningDiagnostic: String {
        let raw = errorMessage ?? preflightErrorMessage ?? "No signing error details are available."
        let pathPattern = #"(?:/private)?/[^\s,;]+"#
        let redacted = raw.replacingOccurrences(of: pathPattern, with: "<local path>", options: .regularExpression)
        return "KagiStore signing diagnostic · engine: \(preferredSigningEngine) · \(redacted)"
    }

    func applyQuickPreset(_ preset: SigningQuickPreset) {
        switch preset {
        case .clean:
            enableAppCloner = false
            customDisplayName = app.name
            customBundleID = app.bundleIdentifier
            customVersion = app.version
            enablePPQProtection = false
            stripWatchApps = false
            stripUnusedLocalizations = false
            selectedEntitlementPreset = .profileDefaults
            manualAppGroupInput = ""
            hasUnauthorizedManualAppGroup = false
        case .clone:
            enableAppCloner = true
            cloneSuffix = cloneSuffix.isEmpty ? "2" : cloneSuffix
            applyCloneSuffix()
        case .emulator:
            signingSheetMode = "pro"
            selectedEntitlementPreset = .emulator
            enableFilesAccess = true
            signingInfoMessage = "Emulator preset selected. JIT, networking, and increased memory are applied only when the active profile authorizes every required entitlement."
        case .minimalQuota:
            if let certificate = certificates.first(where: { !$0.isAppleIDGenerated && $0.revocationStatus.isUsableForSigning && ($0.expirationDate ?? .distantFuture) > .now }) {
                selectSigningIdentity(.certificate, certificate.id)
            } else {
                signingInfoMessage = "No active imported certificate is available; the selected Apple ID may need to create an App ID."
            }
        }
    }

    func selectSigningIdentity(_ newMethod: SigningMethod, _ id: UUID) {
        let currentKey = identityKey
        switch newMethod {
        case .certificate:
            selectedCertificateID = id
            method = .certificate
        case .appleID:
            selectedAppleIDAccountID = id
            method = .appleID
        }
        let nextKey = "\(newMethod == .certificate ? "certificate" : "apple-id"):\(id.uuidString)"
        hasIdentityChangedFromSignedArtifact = app.originKind == "signed"
            && signedArtifactIdentityKey.map { $0 != nextKey } == true
        lastSigningIdentityKey = currentKey
        if let team = newMethod == .certificate
            ? certificates.first(where: { $0.id == id })?.teamIdentifier
            : appleIDAccounts.first(where: { $0.id == id })?.teamIdentifier {
            defaultSigningTeamID = team
        }
    }

    private var identityKey: String? {
        if method == .certificate, let selectedCertificateID { return "certificate:\(selectedCertificateID.uuidString)" }
        if method == .appleID, let selectedAppleIDAccountID { return "apple-id:\(selectedAppleIDAccountID.uuidString)" }
        return nil
    }

    var signedArtifactIdentityKey: String? {
        if app.signedViaAppleID {
            guard let email = app.signingIdentityName?
                .replacingOccurrences(of: "Apple ID (", with: "")
                .replacingOccurrences(of: ")", with: "") else { return nil }
            return appleIDAccounts.first(where: { $0.appleIDEmail == email }).map { "apple-id:\($0.id.uuidString)" }
        }
        return app.signedCertificateID.map { "certificate:\($0.uuidString)" }
    }

    func applyExtensionProfileMode(_ mode: String) {
        switch mode {
        case "mainProfile":
            selectedExtensionProfileIDs = [:]
            strippedExtensionIdentifiers = []
            removeUncoveredExtensions = false
        case "removeExtensions":
            selectedExtensionProfileIDs = [:]
            strippedExtensionIdentifiers = Set(embeddedExtensionIdentifiers)
            removeUncoveredExtensions = false
        default:
            strippedExtensionIdentifiers = []
            removeUncoveredExtensions = false
        }
    }

    func retryFailedSigningStep() {
        guard retryInstallsAfterSigning,
              let artifact = lastSignedArtifact,
              let record = lastSignedRecord,
              let sourceArchive = app.resolveArchiveURL(for: app.originalArchiveURL) ?? app.resolvedArchiveURL else {
            startSigning(installAfterSign: retryInstallsAfterSigning)
            return
        }
        guard signingOperation == nil || signingOperation?.isCancelled == true else { return }
        signingOperation = Task { @MainActor in
            defer { signingOperation = nil }
            isSigning = true
            signingStartedAt = .now
            errorMessage = nil
            preflightErrorMessage = nil
            defer { isSigning = false }
            do {
                let notes = try await container.completeSigning(
                    signed: record,
                    artifact: artifact,
                    sourceArchive: sourceArchive,
                    installRequested: true,
                    deleteUnsignedAfterSigning: deleteUnsignedAfterSigning,
                    in: modelContext
                )
                installTriggeredBundleIdentifier = artifact.bundleIdentifier
                signingInfoMessage = notes.last ?? InstallVerificationState.unverified.userMessage
                await container.diagnostics.record(
                    domain: .library,
                    operation: "install-handoff",
                    stage: "retry-completed",
                    severity: .info,
                    humanSummary: "Installation handoff retry completed without re-signing."
                )
            } catch is CancellationError {
                errorMessage = "Installation retry was cancelled. The signed archive remains available."
            } catch {
                await reportSigningFailure(error)
            }
        }
    }

    func startSigning(installAfterSign: Bool = false) {
        guard signingOperation == nil || signingOperation?.isCancelled == true else { return }
        signingOperation = Task { @MainActor in
            defer { signingOperation = nil }
            await runSigning(installAfterSign: installAfterSign)
        }
    }

    func cancelSigning() {
        signingOperation?.cancel()
    }

    func requestDismiss() {
        if isSigning || isPreflighting {
            showingDismissConfirmation = true
        } else {
            dismiss()
        }
    }

    func resetSigningOptions() {
        customDisplayName = app.name
        customBundleID = app.bundleIdentifier
        customVersion = app.version
        customIconPNGData = nil
        selectedIconPickerItem = nil
        installAfterSigning = false
        deleteUnsignedAfterSigning = false
        enableAppCloner = false
        cloneSuffix = "2"
        enablePPQProtection = false
        stripWatchApps = false
        stripUnusedLocalizations = false
        enableFilesAccess = false
        enableLiquidGlassCompat = false
        patchMinimumOS = false
        minimumOSVersion = app.minimumOSVersion ?? "15.0"
        selectedAppGroups = []
        selectedExtensionProfileIDs = [:]
        strippedExtensionIdentifiers = []
        removeUncoveredExtensions = false
        extensionProfileMode = "separateProfiles"
        customEntitlementsXML = ""
        selectedEntitlementPreset = .profileDefaults
        selectedTweakIDs = Set(tweaks.filter(\.isEnabled).map(\.id))
        manualAppGroupInput = ""
        manualAppGroupMessage = nil
        hasUnauthorizedManualAppGroup = false
    }

    func cleanSigningCache() {
        do {
            try StorageCleaner.clearCache()
            errorMessage = nil
            Task { await runPreflight() }
        } catch {
            errorMessage = "Disposable cache could not be cleared: \(error.localizedDescription)"
        }
    }

    func refreshInstallRouteState() async {
        let record = try? await container.pairingFileStore.latestRecord()
        hasRemotePairingRecord = record?.format == .remotePairing
        hasPairingRecord = record != nil
    }

    func refreshSigningIdentityHealth() async {
        guard method == .certificate,
              let id = selectedCertificateID,
              let certificate = certificates.first(where: { $0.id == id }),
              let p12 = try? await container.vault.data(for: CertificateVaultKeys.p12(id)) else {
            liveRevocationStatusForCard = nil
            return
        }
        let passwordData = try? await container.vault.data(for: CertificateVaultKeys.password(id))
        let profile = try? await container.vault.data(for: CertificateVaultKeys.provision(id))
        guard let passwordData else { return }
        liveRevocationStatusForCard = await container.ocspChecker.checkPKCS12(
            data: p12,
            password: String(data: passwordData, encoding: .utf8) ?? "",
            mobileProvisionData: profile ?? nil
        )
        if liveRevocationStatusForCard == .valid { return }
        if liveRevocationStatusForCard == nil { liveRevocationStatusForCard = certificate.revocationStatus }
    }
}
