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

    enum SigningMethod: String, CaseIterable, Identifiable {
        case certificate = "Certificate (.p12)"
        case appleID = "Free Apple ID"
        var id: String { rawValue }
    }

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
    @State private var customEntitlementsXML = ""
    @State private var isSigning = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                signingIdentitySection
                bundleCustomizationSection
                clonerAndSlimmerSection
                patchesSection
                tweaksSection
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
                    .disabled(isSigning || !hasSelectedIdentity)
                }
            }
            .onAppear {
                customDisplayName = app.name
                customBundleID = app.bundleIdentifier
                customVersion = app.version
                customEntitlementsXML = app.customEntitlementsXML ?? ""
                selectedCertificateID = certificates.first(where: { $0.revocationStatus.isUsableForSigning })?.id ?? certificates.first?.id
                selectedAppleIDAccountID = appleIDAccounts.first?.id
                if selectedCertificateID == nil && selectedAppleIDAccountID != nil {
                    method = .appleID
                }
                selectedTweakIDs = Set(tweaks.filter(\.isEnabled).map(\.id))
            }
        }
    }

    private var hasSelectedIdentity: Bool {
        switch method {
        case .certificate: selectedCertificateID != nil
        case .appleID: selectedAppleIDAccountID != nil
        }
    }

    private var signingIdentitySection: some View {
        Section("Signing Mode") {
            Picker("Identity Source", selection: $method) {
                ForEach(SigningMethod.allCases) { item in
                    Text(item.rawValue).tag(item)
                }
            }
            .pickerStyle(.segmented)

            if method == .certificate {
                if certificates.isEmpty {
                    Text("No certificates imported yet. Add a .p12 + .mobileprovision in Certificates.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    Picker("Certificate", selection: $selectedCertificateID) {
                        ForEach(certificates) { cert in
                            Text("\(cert.name) (\(cert.revocationStatus.displayTitle))")
                                .tag(Optional(cert.id))
                        }
                    }
                }
            } else {
                if appleIDAccounts.isEmpty {
                    Text("No Free Apple ID connected yet. Sign in from Certificates.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    Picker("Apple ID", selection: $selectedAppleIDAccountID) {
                        ForEach(appleIDAccounts) { account in
                            Text("\(account.appleIDEmail) (\(account.teamIdentifier))")
                                .tag(Optional(account.id))
                        }
                    }
                    TextField("Device UDID", text: $deviceUDID)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                }
            }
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

    private var patchesSection: some View {
        Section("Runtime & UI Patches") {
            Picker("Appearance", selection: $appearanceOverride) {
                ForEach(AppearanceOverride.allCases, id: \.self) { mode in
                    Text(mode.displayTitle).tag(mode)
                }
            }
            Toggle("Enable Files App Sharing", isOn: $enableFilesAccess)
            Toggle("Liquid Glass Compatibility Mode", isOn: $enableLiquidGlassCompat)
            Toggle("Lower Minimum iOS Version", isOn: $patchMinimumOS)
            if patchMinimumOS {
                TextField("MinimumOSVersion (e.g. 15.0)", text: $minimumOSVersion)
                    .keyboardType(.decimalPad)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                if !Self.isValidMinimumOS(minimumOSVersion) {
                    Label("Use a dotted numeric version such as 15 or 16.4", systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }
            }
        }
    }

    /// Mirrors `CertificateSigningService.isValidVersionNumber` so the field can warn early.
    static func isValidMinimumOS(_ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = trimmed.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count) else { return false }
        return parts.allSatisfy { !$0.isEmpty && $0.allSatisfy(\.isNumber) }
    }

    private var tweaksSection: some View {
        Section("Tweak Injector (\(selectedTweakIDs.count) Selected)") {
            if tweaks.isEmpty {
                Text("Import tweaks in the Tweaks tab to inject them during signing.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(tweaks) { tweak in
                    Toggle(isOn: Binding(
                        get: { selectedTweakIDs.contains(tweak.id) },
                        set: { enabled in
                            if enabled { selectedTweakIDs.insert(tweak.id) } else { selectedTweakIDs.remove(tweak.id) }
                        }
                    )) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(tweak.name)
                            Text(".\(tweak.kindRaw)\(tweak.requiresSubstrateLoader ? " · Auto-injects ElleKit" : "")")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }

    private var entitlementsSection: some View {
        Section {
            TextEditor(text: $customEntitlementsXML)
                .font(.caption.monospaced())
                .frame(minHeight: 100)
        } header: {
            Text("Custom Entitlements XML (Optional)")
        } footer: {
            Text("Leave blank to inherit the provisioning profile's default entitlements.")
        }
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

        let config = makeConfiguration()
        do {
            let outcome = try await performSignature(
                sourceArchive: sourceArchive,
                configuration: config
            )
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
                cloneSuffix: enableAppCloner ? cloneSuffix : nil
            )
            modelContext.insert(signedRecord)
            try modelContext.save()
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
        let minimumOS = patchMinimumOS && Self.isValidMinimumOS(minimumOSVersion)
            ? minimumOSVersion.trimmingCharacters(in: .whitespacesAndNewlines)
            : nil
        return SigningConfiguration(
            customBundleIdentifier: customBundleID,
            customDisplayName: customDisplayName,
            customVersion: customVersion,
            customEntitlementsXML: entitlements.isEmpty ? nil : customEntitlementsXML,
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
        let hostKey = account.anisetteServerURL.host ?? "default"
        let anisetteRecord = (try? await container.vault.data(
            for: CertificateVaultKeys.anisetteRecord(hostKey)
        ))
        .flatMap { try? JSONDecoder().decode(AnisetteProvisioningRecord.self, from: $0) }
        let artifact = try await container.appleIDSigner.signIPAWithAppleID(
            archiveURL: sourceArchive,
            credentials: creds,
            deviceUDID: deviceUDID,
            deviceName: UIDevice.current.name,
            configuration: configuration,
            hostOSVersion: hostOS,
            existingAnisetteRecord: anisetteRecord,
            outputDirectory: container.signedArchivesDirectory
        )
        return (artifact, nil)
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
