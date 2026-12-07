// Copyright (c) KagiStore. All rights reserved.

import CoreDomain
import CoreInfrastructure
import Foundation
import SigningEngine
import SwiftData
import SwiftUI
import TweakEngine
import UIKit
import UniformTypeIdentifiers

/// Entry namespace for the Library feature.
public enum LibraryFeature {}

/// Library view organizing Downloaded, Imported, and Signed apps with expiry pills, repository update badges, signing sheet, and one-tap Self-Heal re-signing.
struct LibraryView: View {
    let container: AppContainer
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \StoredLibraryApp.addedAt, order: .reverse) private var apps: [StoredLibraryApp]
    @Query(sort: \StoredDiscoverApp.updatedAt, order: .reverse) private var discoverApps: [StoredDiscoverApp]
    @Query(sort: \StoredCertificate.importedAt, order: .reverse) private var certificates: [StoredCertificate]
    @Query(sort: \StoredAppleIDAccount.updatedAt, order: .reverse) private var appleIDAccounts: [StoredAppleIDAccount]
    @Query(sort: \StoredTweak.name) private var tweaks: [StoredTweak]
    @AppStorage("deviceUDID") private var deviceUDID = ""

    @State private var selectedFilter: LibraryBucket = .all
    @State private var searchText = ""
    @State private var showingIPAPicker = false
    @State private var appToSign: StoredLibraryApp?
    @State private var isSelfHealing = false
    @State private var statusMessage: String?

    enum LibraryBucket: String, CaseIterable, Identifiable {
        case all = "All"
        case downloaded = "Downloaded"
        case imported = "Imported"
        case signed = "Signed"
        var id: String { rawValue }
    }

    private var filteredApps: [StoredLibraryApp] {
        apps.filter { app in
            let matchesBucket = selectedFilter == .all || app.originKind == selectedFilter.rawValue.lowercased()
            let matchesSearch = searchText.isEmpty
                || app.name.localizedCaseInsensitiveContains(searchText)
                || app.bundleIdentifier.localizedCaseInsensitiveContains(searchText)
            return matchesBucket && matchesSearch
        }
    }

    private var affectedSignedApps: [StoredLibraryApp] {
        apps.filter { app in
            guard app.originKind == "signed" else { return false }
            if let exp = app.expirationDate, exp.timeIntervalSinceNow <= 2 * 86_400 {
                return true
            }
            if let certID = app.signedCertificateID,
               let cert = certificates.first(where: { $0.id == certID }),
               !cert.revocationStatus.isUsableForSigning {
                return true
            }
            return false
        }
    }

    var body: some View {
        List {
            Section {
                Picker("Category", selection: $selectedFilter) {
                    ForEach(LibraryBucket.allCases) { bucket in
                        Text(bucket.rawValue).tag(bucket)
                    }
                }
                .pickerStyle(.segmented)
                .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                .listRowBackground(Color.clear)
            }

            if !affectedSignedApps.isEmpty {
                Section {
                    HStack(spacing: 12) {
                        Image(systemName: "bolt.heart.fill")
                            .font(.title2)
                            .foregroundStyle(.orange)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Self-Heal Available (\(affectedSignedApps.count))")
                                .font(.headline)
                            Text("Re-sign expiring or revoked apps using your healthiest active certificate or Free Apple ID while preserving bundle IDs, tweaks, and entitlements.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button {
                            Task { await performSelfHeal() }
                        } label: {
                            if isSelfHealing {
                                ProgressView()
                            } else {
                                Text("Re-Sign")
                                    .font(.subheadline.weight(.semibold))
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.orange)
                        .disabled(isSelfHealing)
                    }
                    .padding(.vertical, 4)
                }
            }

            Section {
                if filteredApps.isEmpty {
                    StatusCardView(
                        title: "Library is empty",
                        detail: "Import an .ipa archive or download apps from Discover to sign, clone, slim, and inject tweaks."
                    )
                } else {
                    ForEach(filteredApps) { app in
                        LibraryAppRow(
                            app: app,
                            availableUpdateVersion: availableUpdate(for: app),
                            certificateRevoked: isSignedCertificateRevoked(for: app),
                            onSignTap: { appToSign = app }
                        )
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) {
                                deleteLibraryApp(app)
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                            Button {
                                appToSign = app
                            } label: {
                                Label("Sign", systemImage: "signature")
                            }
                            .tint(.blue)
                        }
                    }
                }
            }
        }
        .navigationTitle("Library")
        .searchable(text: $searchText, prompt: "Search downloaded, imported, or signed apps")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showingIPAPicker = true
                } label: {
                    Image(systemName: "square.and.arrow.down")
                }
                .accessibilityLabel("Import IPA into Library")
            }
        }
        .fileImporter(
            isPresented: $showingIPAPicker,
            allowedContentTypes: [UTType(filenameExtension: "ipa") ?? .data, .archive, .data],
            allowsMultipleSelection: false
        ) { result in
            guard case .success(let urls) = result, let url = urls.first else { return }
            importIPA(from: url)
        }
        .sheet(item: $appToSign) { targetApp in
            SigningSheetView(app: targetApp, container: container)
        }
        .task {
            ingestCompletedDownloads()
        }
        .onChange(of: container.downloads.downloads) { _, _ in
            ingestCompletedDownloads()
        }
        .alert("Library", isPresented: Binding(
            get: { statusMessage != nil },
            set: { if !$0 { statusMessage = nil } }
        )) {
            Button("OK", role: .cancel) { statusMessage = nil }
        } message: {
            Text(statusMessage ?? "")
        }
    }

    private func availableUpdate(for app: StoredLibraryApp) -> String? {
        let baseBundleID = app.bundleIdentifier.components(separatedBy: ".clone.").first ?? app.bundleIdentifier
        let candidates = discoverApps.filter { $0.bundleIdentifier == baseBundleID }
        for candidate in candidates where PreSignValidator.compareVersions(app.version, isLessThan: candidate.version) {
            return candidate.version
        }
        return nil
    }

    private func isSignedCertificateRevoked(for app: StoredLibraryApp) -> Bool {
        guard let certID = app.signedCertificateID,
              let cert = certificates.first(where: { $0.id == certID }) else {
            return false
        }
        return !cert.revocationStatus.isUsableForSigning
    }

    @MainActor
    private func ingestCompletedDownloads() {
        for item in container.downloads.downloads where item.status == .completed {
            guard let localURL = item.localURL,
                  localURL.pathExtension.lowercased() == "ipa",
                  !apps.contains(where: { $0.archiveURL == localURL || $0.originalArchiveURL == localURL }) else {
                continue
            }
            if let imported = try? inspectAndCreateLibraryRecord(from: localURL, originKind: "downloaded") {
                modelContext.insert(imported)
                try? modelContext.save()
            }
        }
    }

    @MainActor
    private func importIPA(from url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }

        do {
            let dest = container.importedArchivesDirectory
                .appendingPathComponent("\(UUID().uuidString.prefix(8))-\(url.lastPathComponent)")
            try FileManager.default.copyItem(at: url, to: dest)
            let record = try inspectAndCreateLibraryRecord(from: dest, originKind: "imported")
            modelContext.insert(record)
            try modelContext.save()
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    private func inspectAndCreateLibraryRecord(from ipaURL: URL, originKind: String) throws -> StoredLibraryApp {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("KagiInspect-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tempDir) }

        try ZipArchiveService.extractArchive(at: ipaURL, to: tempDir, fileManager: fm)
        let payloadDir = tempDir.appendingPathComponent("Payload", isDirectory: true)
        guard let appBundle = (try? fm.contentsOfDirectory(at: payloadDir, includingPropertiesForKeys: nil))?.first(where: { $0.pathExtension.lowercased() == "app" }) else {
            throw KagiError.invalidInput("Selected archive does not contain a Payload/*.app bundle.")
        }

        let osVersion = UIDevice.current.systemVersion
        let report = try container.preSignValidator.validate(
            appBundleURL: appBundle,
            hostOSVersion: osVersion
        )

        return StoredLibraryApp(
            name: report.displayName,
            bundleIdentifier: report.bundleIdentifier,
            version: report.version,
            originKind: originKind,
            archiveURL: ipaURL,
            originalArchiveURL: ipaURL,
            minimumOSVersion: report.minimumOSVersion,
            isFairPlayEncrypted: report.isFairPlayEncrypted
        )
    }

    @MainActor
    private func deleteLibraryApp(_ app: StoredLibraryApp) {
        if let archiveURL = app.archiveURL, archiveURL != app.originalArchiveURL {
            try? FileManager.default.removeItem(at: archiveURL)
        }
        modelContext.delete(app)
        try? modelContext.save()
    }

    @MainActor
    private func performSelfHeal() async {
        guard !isSelfHealing else { return }
        isSelfHealing = true
        defer { isSelfHealing = false }

        let healthyCert = certificates
            .filter { cert in
                cert.revocationStatus.isUsableForSigning && ((cert.expirationDate ?? .distantFuture) > Date())
            }
            .sorted { ($0.expirationDate ?? .distantPast) > ($1.expirationDate ?? .distantPast) }
            .first

        let fallbackAppleID = appleIDAccounts.first
        guard healthyCert != nil || fallbackAppleID != nil else {
            statusMessage = "Import an active certificate or sign in with a Free Apple ID before running Self-Heal."
            return
        }

        let hostOS = UIDevice.current.systemVersion
        var healedCount = 0

        for target in affectedSignedApps {
            guard let sourceArchive = target.originalArchiveURL ?? target.archiveURL,
                  FileManager.default.fileExists(atPath: sourceArchive.path) else {
                continue
            }

            let preservedTweaks = tweaks
                .filter { target.injectedTweakNames.contains($0.fileURL.lastPathComponent) || target.injectedTweakNames.contains($0.name) }
                .map { TweakItem(id: $0.id, name: $0.name, fileURL: $0.fileURL, isEnabled: true) }

            let config = SigningConfiguration(
                customBundleIdentifier: target.bundleIdentifier,
                customDisplayName: target.name,
                customVersion: target.version,
                customEntitlementsXML: target.customEntitlementsXML,
                slimmingOptions: IPASlimmingOptions(cloneSuffix: target.cloneSuffix),
                tweaks: preservedTweaks
            )

            do {
                let artifact: SignedArchiveArtifact
                var usedCertID: UUID?
                if let cert = healthyCert,
                   let p12 = try await container.vault.data(for: CertificateVaultKeys.p12(cert.id)),
                   let passData = try await container.vault.data(for: CertificateVaultKeys.password(cert.id)),
                   let prov = try await container.vault.data(for: CertificateVaultKeys.provision(cert.id)) {
                    let password = String(data: passData, encoding: .utf8) ?? ""
                    artifact = try await container.certificateSigner.signIPA(
                        archiveURL: sourceArchive,
                        p12Data: p12,
                        p12Password: password,
                        mobileProvisionData: prov,
                        configuration: config,
                        hostOSVersion: hostOS,
                        deviceUDID: deviceUDID,
                        revocationStatus: cert.revocationStatus,
                        outputDirectory: container.signedArchivesDirectory
                    )
                    usedCertID = cert.id
                } else if let account = fallbackAppleID,
                          let credData = try await container.vault.data(for: CertificateVaultKeys.appleIDCredentials(account.id)),
                          let creds = try? JSONDecoder().decode(AppleIDDeveloperCredentials.self, from: credData) {
                    artifact = try await container.appleIDSigner.signIPAWithAppleID(
                        archiveURL: sourceArchive,
                        credentials: creds,
                        deviceUDID: deviceUDID,
                        deviceName: UIDevice.current.name,
                        configuration: config,
                        hostOSVersion: hostOS,
                        outputDirectory: container.signedArchivesDirectory
                    )
                } else {
                    continue
                }

                target.archiveURL = artifact.signedIPAURL
                target.signedCertificateID = usedCertID
                target.signingIdentityName = artifact.signingIdentityName
                target.signedViaAppleID = artifact.signedViaAppleID
                target.signedAt = .now
                target.expirationDate = artifact.expirationDate
                healedCount += 1
            } catch {
                statusMessage = "Self-Heal stopped on \(target.name): \(error.localizedDescription)"
                break
            }
        }

        if healedCount > 0 {
            try? modelContext.save()
            statusMessage = "Self-Heal re-signed \(healedCount) app(s) with preserved bundle identifiers and tweaks."
        }
    }
}

private struct LibraryAppRow: View {
    let app: StoredLibraryApp
    let availableUpdateVersion: String?
    let certificateRevoked: Bool
    let onSignTap: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 12)
                .fill(LinearGradient(colors: [.blue.opacity(0.85), .indigo.opacity(0.85)], startPoint: .topLeading, endPoint: .bottomTrailing))
                .frame(width: 46, height: 46)
                .overlay {
                    Image(systemName: app.originKind == "signed" ? "checkmark.seal.fill" : "app.badge.fill")
                        .foregroundStyle(.white)
                }

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(app.name)
                        .font(.headline)
                        .lineLimit(1)
                    if let updateVer = availableUpdateVersion {
                        Text("Update \(updateVer)")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(.blue.opacity(0.15), in: Capsule())
                            .foregroundStyle(.blue)
                    }
                }

                Text("\(app.version) · \(app.bundleIdentifier)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                HStack(spacing: 6) {
                    Text(app.originKind.capitalized)
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color.secondary.opacity(0.14), in: Capsule())

                    if app.isFairPlayEncrypted {
                        Text("FairPlay Encrypted")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(.red.opacity(0.15), in: Capsule())
                            .foregroundStyle(.red)
                    }

                    if certificateRevoked {
                        Text("Revoked")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(.red.opacity(0.15), in: Capsule())
                            .foregroundStyle(.red)
                    } else if let exp = app.expirationDate {
                        ExpiryStatusPill(expirationDate: exp)
                    }
                }
            }

            Spacer()

            Button(app.originKind == "signed" ? "Re-Sign" : "Sign") {
                onSignTap()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(.vertical, 4)
    }
}

private struct ExpiryStatusPill: View {
    let expirationDate: Date

    private var days: Int {
        Calendar.current.dateComponents([.day], from: .now, to: expirationDate).day ?? 0
    }

    private var color: Color {
        if expirationDate <= .now { return .red }
        if days <= 3 { return .orange }
        return .green
    }

    var body: some View {
        Text(expirationDate <= .now ? "Expired" : "Expires in \(max(1, days))d")
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(color.opacity(0.15), in: Capsule())
            .foregroundStyle(color)
    }
}

/// Interactive signing configuration sheet supporting Certificate or Free Apple ID selection, App Cloner, PPQ protection, IPA Slimmer, tweak injection, and custom entitlements XML.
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
        }
    }

    private var tweaksSection: some View {
        Section("Tweak Injection (\(selectedTweakIDs.count) Selected)") {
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

        let config = SigningConfiguration(
            customBundleIdentifier: customBundleID,
            customDisplayName: customDisplayName,
            customVersion: customVersion,
            customEntitlementsXML: customEntitlementsXML.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : customEntitlementsXML,
            appearanceOverride: appearanceOverride,
            enableFilesAccess: enableFilesAccess,
            enableLiquidGlassCompatibility: enableLiquidGlassCompat,
            slimmingOptions: slimOptions,
            tweaks: chosenTweaks
        )

        let hostOS = UIDevice.current.systemVersion

        do {
            let artifact: SignedArchiveArtifact
            var usedCertID: UUID?

            if method == .certificate {
                guard let certID = selectedCertificateID,
                      let cert = certificates.first(where: { $0.id == certID }),
                      let p12 = try await container.vault.data(for: CertificateVaultKeys.p12(certID)),
                      let passData = try await container.vault.data(for: CertificateVaultKeys.password(certID)),
                      let prov = try await container.vault.data(for: CertificateVaultKeys.provision(certID)) else {
                    errorMessage = "Selected certificate credentials could not be read from Keychain."
                    return
                }
                let password = String(data: passData, encoding: .utf8) ?? ""
                artifact = try await container.certificateSigner.signIPA(
                    archiveURL: sourceArchive,
                    p12Data: p12,
                    p12Password: password,
                    mobileProvisionData: prov,
                    configuration: config,
                    hostOSVersion: hostOS,
                    deviceUDID: deviceUDID,
                    revocationStatus: cert.revocationStatus,
                    outputDirectory: container.signedArchivesDirectory
                )
                usedCertID = certID
            } else {
                guard let accountID = selectedAppleIDAccountID,
                      let account = appleIDAccounts.first(where: { $0.id == accountID }),
                      let credData = try await container.vault.data(for: CertificateVaultKeys.appleIDCredentials(accountID)),
                      let creds = try? JSONDecoder().decode(AppleIDDeveloperCredentials.self, from: credData) else {
                    errorMessage = "Free Apple ID session is unavailable. Sign in again from Certificates."
                    return
                }
                let hostKey = account.anisetteServerURL.host ?? "default"
                let anisetteRecord = (try? await container.vault.data(for: CertificateVaultKeys.anisetteRecord(hostKey)))
                    .flatMap { try? JSONDecoder().decode(AnisetteProvisioningRecord.self, from: $0) }
                artifact = try await container.appleIDSigner.signIPAWithAppleID(
                    archiveURL: sourceArchive,
                    credentials: creds,
                    deviceUDID: deviceUDID,
                    deviceName: UIDevice.current.name,
                    configuration: config,
                    hostOSVersion: hostOS,
                    existingAnisetteRecord: anisetteRecord,
                    outputDirectory: container.signedArchivesDirectory
                )
            }

            let signedRecord = StoredLibraryApp(
                name: artifact.displayName,
                bundleIdentifier: artifact.bundleIdentifier,
                version: artifact.version,
                sourceID: app.sourceID,
                originKind: "signed",
                archiveURL: artifact.signedIPAURL,
                originalArchiveURL: sourceArchive,
                minimumOSVersion: app.minimumOSVersion,
                isFairPlayEncrypted: false,
                signedCertificateID: usedCertID,
                signingIdentityName: artifact.signingIdentityName,
                signedViaAppleID: artifact.signedViaAppleID,
                signedAt: .now,
                expirationDate: artifact.expirationDate,
                injectedTweakNames: artifact.injectedTweakNames,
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
}
