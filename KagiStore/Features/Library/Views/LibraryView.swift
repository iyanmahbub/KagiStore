// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreArchives
import KagiStoreDomain
import MachO
import Network
import Signing
import Storage
import SwiftData
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Entry namespace for the Library feature.
public enum LibraryFeature {}
/// Organizes Downloaded, Imported, and Signed apps with expiry pills, update badges,
/// a signing sheet, and one-tap certificate renewal.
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
    @State private var appToClone: StoredLibraryApp?
    @State private var profileRenewalApp: StoredLibraryApp?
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
            LibraryOverviewCard(
                appCount: apps.count,
                signedCount: apps.filter { $0.originKind == "signed" }.count,
                importedCount: apps.filter { $0.originKind == "imported" }.count
            )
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
                            Text("Certificate Renewal Available (\(affectedSignedApps.count))")
                                .font(.headline)
                            Text("""
    Re-sign expiring or revoked apps with your healthiest active certificate or Free Apple ID,
    preserving bundle IDs, tweaks, and entitlements.
    """)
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
                                Text("Renew")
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
                        detail: "Import an .ipa archive or download apps from Discover to sign, clone, slim, "
                            + "and inject tweaks."
                    )
                } else {
                    ForEach(filteredApps) { app in
                        LibraryAppRow(
                            app: app,
                            availableUpdateVersion: availableUpdate(for: app),
                            certificateRevoked: isSignedCertificateRevoked(for: app),
                            onSignTap: { appToSign = app },
                            onCloneTap: { appToClone = app },
                            onFastRenewTap: { profileRenewalApp = app }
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
                NavigationLink {
                    VirtualContainerListView(container: container)
                } label: {
                    Image(systemName: "shippingbox")
                }
                .accessibilityLabel("Virtual containers")
            }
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
        .sheet(item: $appToClone) { targetApp in
            BatchCloneSheet(app: targetApp, existingApps: apps, container: container)
        }
        .sheet(item: $profileRenewalApp) { targetApp in
            ProfileRenewalSheet(app: targetApp, container: container)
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
        var didInsert = false
        for item in container.downloads.downloads where item.status == .completed {
            guard let localURL = item.localURL,
                  localURL.pathExtension.lowercased() == "ipa",
                  !apps.contains(where: { $0.archiveURL == localURL || $0.originalArchiveURL == localURL }) else {
                continue
            }
            if let imported = try? inspectAndCreateLibraryRecord(from: localURL, originKind: "downloaded") {
                modelContext.insert(imported)
                try? modelContext.save()
                didInsert = true
            }
        }
        if didInsert {
            Task { await container.indexLibraryForSpotlight() }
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
            Task { await container.indexLibraryForSpotlight() }
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    private func inspectAndCreateLibraryRecord(
        from ipaURL: URL,
        originKind: String
    ) throws -> StoredLibraryApp {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent(
            "KagiInspect-\(UUID().uuidString)",
            isDirectory: true
        )
        defer { try? fm.removeItem(at: tempDir) }

        try ZipArchiveService.extractArchive(at: ipaURL, to: tempDir, fileManager: fm)
        guard let appBundle = tempDir.firstPayloadAppBundle(fileManager: fm) else {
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
        Task { await LibrarySpotlightIndexer.remove(app) }
    }

    @MainActor
    private func performSelfHeal() async {
        guard !isSelfHealing else { return }
        isSelfHealing = true
        defer { isSelfHealing = false }

        let healthyCert = certificates
            .filter { cert in
                cert.revocationStatus.isUsableForSigning
                    && ((cert.expirationDate ?? .distantFuture) > Date())
            }
            .sorted { ($0.expirationDate ?? .distantPast) > ($1.expirationDate ?? .distantPast) }
            .first
        let fallbackAppleID = appleIDAccounts.first
        guard healthyCert != nil || fallbackAppleID != nil else {
            statusMessage = """
            Import an active certificate or sign in with a Free Apple ID before running certificate renewal.
            """
            return
        }

        var healedCount = 0
        for target in affectedSignedApps {
            guard let sourceArchive = target.originalArchiveURL ?? target.archiveURL,
                  FileManager.default.fileExists(atPath: sourceArchive.path) else {
                continue
            }
            do {
                let outcome = try await resign(
                    target,
                    sourceArchive: sourceArchive,
                    healthyCert: healthyCert,
                    fallbackAppleID: fallbackAppleID
                )
                guard let outcome else { continue }
                target.archiveURL = outcome.artifact.signedIPAURL
                target.signedCertificateID = outcome.certificateID
                target.signingIdentityName = outcome.artifact.signingIdentityName
                target.signedViaAppleID = outcome.artifact.signedViaAppleID
                target.signedAt = .now
                target.expirationDate = outcome.artifact.expirationDate
                healedCount += 1
            } catch {
                statusMessage = "Certificate renewal stopped on \(target.name): \(error.localizedDescription)"
                break
            }
        }

        if healedCount > 0 {
            try? modelContext.save()
            await container.indexLibraryForSpotlight()
            statusMessage = """
            Certificate renewal re-signed \(healedCount) app(s) with preserved bundle identifiers and tweaks.
            """
        }
    }

    /// Re-signs one affected app with the healthiest certificate, falling back to a Free Apple ID.
    /// Returns `nil` when neither identity has usable credentials in the Keychain.
    private func resign(
        _ target: StoredLibraryApp,
        sourceArchive: URL,
        healthyCert: StoredCertificate?,
        fallbackAppleID: StoredAppleIDAccount?
    ) async throws -> (artifact: SignedArchiveArtifact, certificateID: UUID?)? {
        let preservedTweaks = tweaks
            .filter {
                target.injectedTweakNames.contains($0.fileURL.lastPathComponent)
                    || target.injectedTweakNames.contains($0.name)
            }
            .map { TweakItem(id: $0.id, name: $0.name, fileURL: $0.fileURL, isEnabled: true) }
        let config = SigningConfiguration(
            customBundleIdentifier: target.bundleIdentifier,
            customDisplayName: target.name,
            customVersion: target.version,
            customEntitlementsXML: target.customEntitlementsXML,
            slimmingOptions: IPASlimmingOptions(cloneSuffix: target.cloneSuffix),
            tweaks: preservedTweaks
        )
        let hostOS = UIDevice.current.systemVersion

        if let cert = healthyCert,
           let p12 = try await container.vault.data(for: CertificateVaultKeys.p12(cert.id)),
           let passData = try await container.vault.data(for: CertificateVaultKeys.password(cert.id)),
           let prov = try await container.vault.data(for: CertificateVaultKeys.provision(cert.id)) {
            let password = String(data: passData, encoding: .utf8) ?? ""
            let artifact = try await container.certificateSigner.signIPA(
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
            return (artifact, cert.id)
        }
        if let account = fallbackAppleID,
           let credData = try await container.vault.data(
               for: CertificateVaultKeys.appleIDCredentials(account.id)
           ),
           let creds = try? JSONDecoder().decode(AppleIDDeveloperCredentials.self, from: credData) {
            let existingRecord = await AnisetteRecordVault.load(
                serverURL: account.anisetteServerURL,
                vault: container.vault
            )
            let result = try await container.appleIDSigner.signIPAWithAppleIDAndRecord(
                archiveURL: sourceArchive,
                credentials: creds,
                deviceUDID: deviceUDID,
                deviceName: UIDevice.current.name,
                configuration: config,
                hostOSVersion: hostOS,
                existingAnisetteRecord: existingRecord,
                outputDirectory: container.signedArchivesDirectory
            )
            try await AnisetteRecordVault.save(
                result.anisetteRecord,
                serverURL: account.anisetteServerURL,
                vault: container.vault
            )
            return (result.artifact, nil)
        }
        return nil
    }
}
