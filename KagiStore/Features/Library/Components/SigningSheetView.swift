// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreDomain
import MachO
import Signing
import Storage
import SwiftData
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Signing configuration sheet: Certificate or Free Apple ID selection, App Cloner,
/// PPQ protection, IPA Slimmer, tweak injection, and custom entitlements XML.
struct SigningSheetView: View {
    let app: StoredLibraryApp
    let container: AppContainer
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \StoredCertificate.importedAt, order: .reverse) private var certificates: [StoredCertificate]
    @Query(sort: \StoredAppleIDAccount.updatedAt, order: .reverse) private var appleIDAccounts: [StoredAppleIDAccount]
    @Query(sort: \StoredTweak.name) private var tweaks: [StoredTweak]
    @AppStorage("deviceUDID") private var deviceUDID = ""

    @State private var method: SigningMethod = .certificate
    @State private var selectedCertificateID: UUID?
    @State private var selectedAppleIDAccountID: UUID?
    @State private var customDisplayName = ""
    @State private var customBundleID = ""
    @State private var customVersion = ""
    @State private var enableAppCloner = false
    @State private var cloneSuffix = "2"
    @State private var enablePPQProtection = false
    @State private var stripWatchApps = true
    @State private var stripUnusedLocalizations = false
    @State private var appearanceOverride: AppearanceOverride = .automatic
    @State private var enableFilesAccess = false
    @State private var enableLiquidGlassCompat = false
    @State private var patchMinimumOS = false
    @State private var minimumOSVersion = "15.0"
    @State private var selectedTweakIDs: Set<UUID> = []
    @State private var authorizedAppGroups: [String] = []
    @State private var selectedAppGroups: Set<String> = []
    @State private var embeddedExtensionIdentifiers: [String] = []
    @State private var selectedExtensionProfileIDs: [String: UUID] = [:]
    @State private var removeUncoveredExtensions = false
    @State private var isLoadingExtensionIdentifiers = false
    @State private var extensionProfileLoadError: String?
    @State private var customEntitlementsXML = ""
    @State private var selectedEntitlementPreset: SigningEntitlementPreset = .profileDefaults
    @State private var isSigning = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                SigningIdentitySection(
                    certificates: certificates,
                    appleIDAccounts: appleIDAccounts,
                    method: $method,
                    selectedCertificateID: $selectedCertificateID,
                    selectedAppleIDAccountID: $selectedAppleIDAccountID,
                    deviceUDID: $deviceUDID
                )
                bundleCustomizationSection
                clonerAndSlimmerSection
                RuntimePatchSigningSection(
                    appearanceOverride: $appearanceOverride,
                    enableFilesAccess: $enableFilesAccess,
                    enableLiquidGlassCompatibility: $enableLiquidGlassCompat,
                    patchMinimumOS: $patchMinimumOS,
                    minimumOSVersion: $minimumOSVersion
                )
                TweakSelectionSection(tweaks: tweaks, selectedTweakIDs: $selectedTweakIDs)
                appGroupsSection
                extensionProfilesSection
                entitlementsSection

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .foregroundStyle(.red)
                            .font(.footnote)
                    }
                }
            }
            .navigationTitle("Sign \(app.name)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        Task { await runSigning() }
                    } label: {
                        if isSigning { ProgressView() } else { Text("Sign Now") }
                    }
                    .disabled(isSigning || isLoadingExtensionIdentifiers || !hasSelectedIdentity)
                }
            }
            .onAppear {
                customDisplayName = app.name
                customBundleID = app.bundleIdentifier
                customVersion = app.version
                customEntitlementsXML = app.customEntitlementsXML ?? ""
                selectedEntitlementPreset = customEntitlementsXML.isEmpty ? .profileDefaults : .custom
                selectedCertificateID = certificates.first(where: { $0.revocationStatus.isUsableForSigning })?.id ?? certificates.first?.id
                selectedAppleIDAccountID = appleIDAccounts.first?.id
                if selectedCertificateID == nil && selectedAppleIDAccountID != nil {
                    method = .appleID
                }
                selectedTweakIDs = Set(tweaks.filter(\.isEnabled).map(\.id))
            }
            .task(id: "\(method.rawValue)-\(selectedCertificateID?.uuidString ?? "none")") {
                await loadAuthorizedAppGroups()
            }
            .task(id: (app.originalArchiveURL ?? app.archiveURL)?.absoluteString ?? "missing-archive") {
                await loadExtensionIdentifiers()
            }
        }
    }

    private var hasSelectedIdentity: Bool {
        switch method {
        case .certificate: selectedCertificateID != nil
        case .appleID: selectedAppleIDAccountID != nil
        }
    }

    private var extensionProfileCandidates: [StoredCertificate] {
        guard let selectedCertificateID,
              let selectedTeam = certificates.first(where: { $0.id == selectedCertificateID })?.teamIdentifier else {
            return certificates
        }
        return certificates.filter { $0.teamIdentifier == selectedTeam }
    }

    @MainActor
    private func loadAuthorizedAppGroups() async {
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
    private func loadExtensionIdentifiers() async {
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

    private var bundleCustomizationSection: some View {
        Section("App Identity") {
            TextField("Display Name", text: $customDisplayName)
            TextField("Bundle Identifier", text: $customBundleID)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            TextField("Version", text: $customVersion)
                .textInputAutocapitalization(.never)
        }
    }

    private var clonerAndSlimmerSection: some View {
        Section("App Cloner, PPQ & IPA Slimmer") {
            Toggle("App Cloner (Side-by-Side Install)", isOn: $enableAppCloner)
            if enableAppCloner {
                TextField("Clone Suffix (e.g. work, 2)", text: $cloneSuffix)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }
            Toggle("PPQ Anti-Revoke Bundle Protection", isOn: $enablePPQProtection)
            Toggle("Strip Embedded Watch/ Companion Apps", isOn: $stripWatchApps)
            Toggle("Strip Unused .lproj Localizations", isOn: $stripUnusedLocalizations)
        }
    }

    @ViewBuilder
    private var appGroupsSection: some View {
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
    private var extensionProfilesSection: some View {
        if method == .certificate {
            ExtensionProfilesSigningSection(
                identifiers: embeddedExtensionIdentifiers,
                candidates: extensionProfileCandidates,
                isLoading: isLoadingExtensionIdentifiers,
                loadError: extensionProfileLoadError,
                selectedProfileIDs: $selectedExtensionProfileIDs,
                removeUncoveredExtensions: $removeUncoveredExtensions
            )
        }
    }

    private var entitlementsSection: some View {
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
    private func runSigning() async {
        guard let sourceArchive = app.originalArchiveURL ?? app.archiveURL else {
            errorMessage = "Source .ipa file could not be found in local storage."
            return
        }
        isSigning = true
        errorMessage = nil
        defer { isSigning = false }

        do {
            let stagedExtensions: StagedExtensionProfileAssignments
            if method == .certificate {
                stagedExtensions = try await ExtensionProfileAssignmentStager.stage(
                    selectedProfileIDs: selectedExtensionProfileIDs,
                    extensionIdentifiers: embeddedExtensionIdentifiers,
                    eligibleProfileIDs: Set(extensionProfileCandidates.map(\.id)),
                    vault: container.vault
                )
            } else {
                stagedExtensions = StagedExtensionProfileAssignments(assignments: [], directory: nil)
            }
            defer {
                if let directory = stagedExtensions.directory {
                    try? FileManager.default.removeItem(at: directory)
                }
            }
            var config = makeConfiguration()
            config.extensionProfiles = stagedExtensions.assignments
            config.removeUncoveredExtensions = method == .certificate && removeUncoveredExtensions
            let outcome = try await performSignature(
                sourceArchive: sourceArchive,
                configuration: config
            )
            if method == .appleID,
               let accountID = selectedAppleIDAccountID,
               let account = appleIDAccounts.first(where: { $0.id == accountID }) {
                _ = try? await AppleIDUsageRefresher.refresh(
                    account: account,
                    container: container,
                    modelContext: modelContext
                )
            }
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
                customEntitlementsXML: config.customEntitlementsXML,
                cloneSuffix: enableAppCloner ? cloneSuffix : app.cloneSuffix
            )
            modelContext.insert(signedRecord)
            try modelContext.save()
            await container.indexLibraryForSpotlight()
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Snapshots the sheet's options into the value type the signers consume.
    private func makeConfiguration() -> SigningConfiguration {
        let chosenTweaks = tweaks
            .filter { selectedTweakIDs.contains($0.id) }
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
            tweaks: chosenTweaks
        )
    }

    /// Dispatches to the certificate or Free Apple ID signer, throwing on missing credentials.
    private func performSignature(
        sourceArchive: URL,
        configuration: SigningConfiguration
    ) async throws -> (artifact: SignedArchiveArtifact, certificateID: UUID?) {
        let hostOS = UIDevice.current.systemVersion
        if method == .certificate {
            guard let certID = selectedCertificateID,
                  let cert = certificates.first(where: { $0.id == certID }),
                  let p12 = try await container.vault.data(for: CertificateVaultKeys.p12(certID)),
                  let passData = try await container.vault.data(for: CertificateVaultKeys.password(certID)),
                  let prov = try await container.vault.data(for: CertificateVaultKeys.provision(certID)) else {
                throw SigningSheetError.missingCertificateCredentials
            }
            let password = String(data: passData, encoding: .utf8) ?? ""
            let artifact = try await container.certificateSigner.signIPA(
                archiveURL: sourceArchive,
                p12Data: p12,
                p12Password: password,
                mobileProvisionData: prov,
                configuration: configuration,
                hostOSVersion: hostOS,
                deviceUDID: deviceUDID,
                revocationStatus: cert.revocationStatus,
                outputDirectory: container.signedArchivesDirectory
            )
            return (artifact, certID)
        }

        guard let accountID = selectedAppleIDAccountID,
              let account = appleIDAccounts.first(where: { $0.id == accountID }),
              let credData = try await container.vault.data(
                  for: CertificateVaultKeys.appleIDCredentials(accountID)
              ),
              let creds = try? JSONDecoder().decode(AppleIDDeveloperCredentials.self, from: credData) else {
            throw SigningSheetError.missingAppleIDSession
        }
        let anisetteRecord = await AnisetteRecordVault.load(
            serverURL: account.anisetteServerURL,
            vault: container.vault
        )
        let result = try await container.appleIDSigner.signIPAWithAppleIDAndRecord(
            archiveURL: sourceArchive,
            credentials: creds,
            deviceUDID: deviceUDID,
            deviceName: UIDevice.current.name,
            configuration: configuration,
            hostOSVersion: hostOS,
            existingAnisetteRecord: anisetteRecord,
            outputDirectory: container.signedArchivesDirectory
        )
        try await AnisetteRecordVault.save(
            result.anisetteRecord,
            serverURL: account.anisetteServerURL,
            vault: container.vault
        )
        return (result.artifact, nil)
    }
}

/// Failures surfaced by the signing sheet before reaching a signer.
enum SigningSheetError: LocalizedError {
    case missingCertificateCredentials
    case missingAppleIDSession

    var errorDescription: String? {
        switch self {
        case .missingCertificateCredentials:
            "Selected certificate credentials could not be read from Keychain."
        case .missingAppleIDSession:
            "Free Apple ID session is unavailable. Sign in again from Certificates."
        }
    }
}
