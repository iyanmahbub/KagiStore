//
//  CertificatesView.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
import UIKit
import CryptoKit
import KagiStoreKit
import UniformTypeIdentifiers

/// Certificates: identities, profiles, and account sign-in.
struct CertificatesView: View {
    @EnvironmentObject private var signingStore: SigningStore
    @EnvironmentObject private var settingsStore: SettingsStore
    @EnvironmentObject private var environment: AppEnvironment
    @EnvironmentObject private var libraryStore: LibraryStore

    @State private var showSignIn = false
    @State private var showDiagnosticLogs = false
    @State private var showImportSheet = false
    @State private var importSheetStartsWithZIP = false
    @State private var pendingP12: URL?
    @State private var pendingP12Password = ""
    @State private var isSubmittingPendingP12 = false
    @State private var exportedIdentity: ExportedPKCS12Document?
    @State private var pendingExportP12: Data?
    @State private var pendingExportPassword = ""
    @State private var pendingProtectedExport: Data?
    @State private var pendingIdentityRemoval: String?
    @State private var pendingProfileRemoval: String?
    @State private var identityFilter: LifecycleFilter = .all
    @State private var profileFilter: LifecycleFilter = .all
    @State private var lifecycleSort: LifecycleSort = .expiration
    @State private var teamQuery = ""
    /// Which certificate signing will start from. Selection lives here rather
    /// than in the store because it is a screen's intent, not a persisted fact:
    /// the signer revalidates the identity it is handed.
    @State private var selectedIdentityReference: String?
    /// Rebuilt in a task: the tracker reads and writes defaults.
    @State private var appIDReport: AppIDSlotReport?
    @State private var profileBundleIdentifier = ""
    @State private var isProvisioningProfile = false
    @State private var isRegisteringAppID = false
    @State private var pendingPortalAppIDRemoval: AppleDeveloperPortalClient.AppID?
    @State private var pendingPortalCertificateRevocation: AppleDeveloperPortalClient.DevelopmentCertificate?
    @State private var portalAppGroupIdentifier = ""
    @State private var portalAppGroupName = ""
    @State private var isCreatingPortalAppGroup = false
    @State private var pendingPortalAppGroupRemoval: AppleDeveloperPortalClient.AppGroup?
    @State private var pendingPortalAppGroupRename: AppleDeveloperPortalClient.AppGroup?
    @State private var portalAppGroupRenameName = ""
    @State private var appGroupAssignmentTarget: AppleDeveloperPortalClient.AppID?
    @State private var selectedAppGroupIDs: Set<String> = []
    @State private var showAppGroupAssignment = false
    @State private var isLoadingAppGroupAssignment = false
    @State private var exportedCertificateRequest: ExportedCertificateRequestDocument?
    @State private var isImportingIssuedCertificate = false

    private enum LifecycleFilter: String, CaseIterable, Identifiable {
        case all = "All"
        case actionNeeded = "Action needed"
        case usable = "Usable"
        case expired = "Expired"
        case notYetValid = "Not yet valid"
        case invalid = "Invalid"
        case missingPrivateKey = "Missing private key"
        case unsupported = "Unsupported"
        case revocationUnknown = "Revocation not verified"
        case revoked = "Verified revoked"
        case within7Days = "Within 7 days"
        case within30Days = "Within 30 days"
        case within90Days = "Within 90 days"
        case unverified = "Unverified"

        var id: String { rawValue }
    }

    private enum LifecycleSort: String, CaseIterable, Identifiable {
        case expiration = "Expiration"
        case status = "Status"
        case team = "Team"

        var id: String { rawValue }
    }

    var body: some View {
        NavigationStack {
            certificatesPortalDialogsView
        }
    }

    private var certificatesBaseView: some View {
        ZStack {
            screenBackground()
            content
        }
        .navigationTitle("Certificates")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                CertificatesImportToolbarMenu(
                    onImportCertificate: {
                        importSheetStartsWithZIP = false
                        showImportSheet = true
                    },
                    onImportArchive: {
                        importSheetStartsWithZIP = true
                        showImportSheet = true
                    },
                    onAppleID: { showSignIn = true })
            }
        }
    }

    private var certificatesImportView: some View {
        certificatesBaseView
            .sheet(isPresented: $showImportSheet) {
                ImportCertificateSheet(startsWithZIPImport: importSheetStartsWithZIP)
                    .kagiEnvironment()
            }
            .fileExporter(
                isPresented: Binding(
                    get: { exportedIdentity != nil },
                    set: { if !$0 { exportedIdentity = nil } }
                ),
                document: exportedIdentity,
                contentType: .pkcs12
            ) { result in
                if case .failure(let error) = result {
                    signingStore.lastError =
                        "Could not export the certificate: "
                        + error.localizedDescription
                }
            }
            .fileExporter(
                isPresented: Binding(
                    get: { exportedCertificateRequest != nil },
                    set: { if !$0 { exportedCertificateRequest = nil } }
                ),
                document: exportedCertificateRequest,
                contentType: .data,
                defaultFilename: "KagiStore-Development.certSigningRequest"
            ) { result in
                if case .failure(let error) = result {
                    signingStore.lastError =
                        "Could not export the certificate request: " + error.localizedDescription
                }
            }
            .fileImporter(
                isPresented: $isImportingIssuedCertificate,
                allowedContentTypes: [.data],
                allowsMultipleSelection: false
            ) { result in
                do {
                    guard let request = signingStore.pendingCertificateRequest,
                        let url = try result.get().first
                    else {
                        throw StoreError.preconditionFailed(
                            "Create and export a certificate request before importing its certificate.")
                    }
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    let values = try url.resourceValues(forKeys: [
                        .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey,
                    ])
                    guard values.isRegularFile == true,
                        values.isSymbolicLink != true,
                        let size = values.fileSize,
                        size > 0,
                        size <= 8 * PKCS12Identity.maximumImportSize
                    else {
                        throw StoreError.preconditionFailed(
                            "The selected certificate file is not a regular file or exceeds the safe size limit.")
                    }
                    let data = try Data(contentsOf: url, options: [.mappedIfSafe])
                    let certificates = try Self.parseCertificateFile(data)
                    guard let leaf = certificates.first else {
                        throw StoreError.preconditionFailed("The selected file contains no X.509 certificate.")
                    }
                    let issued = CertificateIssuer.IssuedCertificate(
                        certificateDER: leaf,
                        chainDER: Array(certificates.dropFirst()))
                    if signingStore.importIssuedCertificate(
                        request: request,
                        issuedCertificate: issued)
                    {
                        signingStore.clearPendingCertificateRequest()
                    }
                } catch {
                    signingStore.lastError =
                        "Could not import the Apple-issued certificate: " + error.localizedDescription
                }
            }
    }

    private var certificatesCredentialView: some View {
        certificatesImportView
            .sheet(
                isPresented: Binding(
                    get: { pendingExportP12 != nil },
                    set: { if !$0 { pendingExportP12 = nil; pendingExportPassword = "" } }
                ),
                onDismiss: {
                    if let protected = pendingProtectedExport {
                        exportedIdentity = ExportedPKCS12Document(data: protected)
                        pendingProtectedExport = nil
                    }
                }
            ) {
                PKCS12ExportPasswordSheet { newPassword in
                    guard let original = pendingExportP12 else { return }
                    do {
                        let protected = try PasswordProtectedPKCS12Archive.reencrypt(
                            original,
                            oldPassword: pendingExportPassword,
                            newPassword: newPassword)
                        pendingProtectedExport = protected
                    } catch {
                        signingStore.lastError =
                            "Could not protect the certificate export: "
                            + error.localizedDescription
                    }
                    pendingExportP12 = nil
                    pendingExportPassword = ""
                }
            }
            .sheet(
                isPresented: Binding(
                    get: { pendingP12 != nil },
                    set: {
                        if !$0 {
                            if !isSubmittingPendingP12 {
                                environment.clearPendingCertificateHandoff()
                            }
                            isSubmittingPendingP12 = false
                            pendingP12 = nil
                            pendingP12Password = ""
                        }
                    }
                )
            ) {
                PasswordPromptSheet(initialPassword: pendingP12Password) { password in
                    guard let url = pendingP12 else { return false }
                    isSubmittingPendingP12 = true
                    defer { isSubmittingPendingP12 = false }
                    do {
                        let p12Data = try readCredentialFile(
                            from: url,
                            maximumSize: Int64(PKCS12Identity.maximumImportSize))
                        let imported = signingStore.importP12(
                            data: p12Data,
                            password: password,
                            profileData: environment.pendingProvisionData)
                        guard imported else {
                            if signingStore.lastError == nil {
                                signingStore.lastError = "The certificate could not be imported into the signing vault."
                            }
                            return false
                        }
                        environment.clearPendingCertificateHandoff()
                        pendingP12 = nil
                        pendingP12Password = ""
                        return true
                    } catch {
                        signingStore.lastError = "Could not read the staged certificate: " + error.localizedDescription
                        return false
                    }
                }
            }
    }

    private var certificatesAccountView: some View {
        certificatesCredentialView
            .sheet(isPresented: $showSignIn) {
                AppleIDSignInSheet(prefillEmail: signingStore.expiredAppleAccountEmail)
                    .kagiEnvironment()
            }
            .sheet(isPresented: $showDiagnosticLogs) {
                DiagnosticLogsView()
                    .kagiEnvironment()
            }
            .onChange(of: environment.pendingP12URL, initial: true) { _, staged in
                guard let staged else { return }
                pendingP12 = staged
                pendingP12Password = environment.pendingP12Password ?? ""
                environment.pendingP12Password = nil
                environment.pendingP12URL = nil
            }
    }

    private var certificatesAlertView: some View {
        certificatesAccountView
            .alert(
                "Import",
                isPresented: Binding(
                    get: { signingStore.lastError != nil && pendingP12 == nil && !showSignIn },
                    set: { if !$0 { signingStore.lastError = nil } }
                )
            ) {
                Button("View Logs") {
                    signingStore.lastError = nil
                    showDiagnosticLogs = true
                }
                .accessibilityIdentifier("certificates.error.viewLogs")
                Button("OK", role: .cancel) {}
            } message: {
                // The engine's own wording stays verbatim; a remedy is added only
                // when one can be named for the cause it describes.
                if let remedy = SigningFailureRemedy.guidance(for: signingStore.lastError ?? "") {
                    Text("\(signingStore.lastError ?? "")\n\n\(remedy)")
                } else {
                    Text(signingStore.lastError ?? "")
                }
            }
            .confirmationDialog(
                "Remove this signing identity?",
                isPresented: Binding(
                    get: { pendingIdentityRemoval != nil },
                    set: { if !$0 { pendingIdentityRemoval = nil } }),
                titleVisibility: .visible
            ) {
                Button("Remove Certificate", role: .destructive) {
                    guard let reference = pendingIdentityRemoval else { return }
                    do {
                        try signingStore.removeIdentity(stableReference: reference)
                    } catch {
                        signingStore.lastError = "Could not remove the certificate: \(error.localizedDescription)"
                    }
                    pendingIdentityRemoval = nil
                }
            } message: {
                Text("Its private credential will be removed from this device's Keychain. Signing history is retained.")
            }
            .confirmationDialog(
                "Remove this provisioning profile?",
                isPresented: Binding(
                    get: { pendingProfileRemoval != nil },
                    set: { if !$0 { pendingProfileRemoval = nil } }),
                titleVisibility: .visible
            ) {
                Button("Remove Profile", role: .destructive) {
                    guard let uuid = pendingProfileRemoval else { return }
                    do {
                        try signingStore.removeProfile(uuid: uuid)
                    } catch {
                        signingStore.lastError = "Could not remove the profile: \(error.localizedDescription)"
                    }
                    pendingProfileRemoval = nil
                }
            } message: {
                Text("Signing jobs that selected this profile will be revalidated and blocked until a compatible profile is selected.")
            }
    }

    private var certificatesPortalDialogsView: some View {
        certificatesAlertView
            .confirmationDialog(
                "Delete this App ID from Apple?",
                isPresented: Binding(
                    get: { pendingPortalAppIDRemoval != nil },
                    set: { if !$0 { pendingPortalAppIDRemoval = nil } }),
                titleVisibility: .visible
            ) {
                Button("Delete App ID", role: .destructive) {
                    guard let appID = pendingPortalAppIDRemoval,
                        let teamIdentifier = portalTeamIdentifier
                    else {
                        pendingPortalAppIDRemoval = nil
                        return
                    }
                    Task {
                        _ = await signingStore.deletePortalAppID(
                            appID, teamIdentifier: teamIdentifier)
                    }
                    pendingPortalAppIDRemoval = nil
                }
                Button("Cancel", role: .cancel) {
                    pendingPortalAppIDRemoval = nil
                }
            } message: {
                Text(
                    "Apple will remove \(pendingPortalAppIDRemoval?.identifier ?? "this bundle identifier"). Existing profiles that depend on it may stop working. This cannot be undone here."
                )
            }
            .confirmationDialog(
                "Delete this App Group?",
                isPresented: Binding(
                    get: { pendingPortalAppGroupRemoval != nil },
                    set: { if !$0 { pendingPortalAppGroupRemoval = nil } }),
                titleVisibility: .visible
            ) {
                Button("Delete App Group", role: .destructive) {
                    guard let group = pendingPortalAppGroupRemoval,
                        let teamIdentifier = portalTeamIdentifier
                    else {
                        pendingPortalAppGroupRemoval = nil
                        return
                    }
                    Task {
                        _ = await signingStore.deletePortalAppGroup(
                            group, teamIdentifier: teamIdentifier)
                    }
                    pendingPortalAppGroupRemoval = nil
                }
                Button("Cancel", role: .cancel) { pendingPortalAppGroupRemoval = nil }
            } message: {
                Text(
                    "Deleting \(pendingPortalAppGroupRemoval?.identifier ?? "this App Group") can break apps and extensions that rely on its shared container. This cannot be undone."
                )
            }
            .alert(
                "Rename App Group",
                isPresented: Binding(
                    get: { pendingPortalAppGroupRename != nil },
                    set: { if !$0 { pendingPortalAppGroupRename = nil } })
            ) {
                TextField("Name", text: $portalAppGroupRenameName)
                Button("Save") {
                    guard let group = pendingPortalAppGroupRename,
                        let teamIdentifier = portalTeamIdentifier
                    else { pendingPortalAppGroupRename = nil; return }
                    Task {
                        _ = await signingStore.renamePortalAppGroup(
                            group, name: portalAppGroupRenameName,
                            teamIdentifier: teamIdentifier)
                    }
                    pendingPortalAppGroupRename = nil
                }
                Button("Cancel", role: .cancel) { pendingPortalAppGroupRename = nil }
            } message: {
                Text("The App Group identifier remains unchanged.")
            }
            .sheet(isPresented: $showAppGroupAssignment) {
                NavigationStack {
                    List {
                        if let target = appGroupAssignmentTarget {
                            Section("App ID") {
                                Text(target.identifier)
                                    .font(.caption.monospaced())
                                    .textSelection(.enabled)
                            }
                        }
                        Section("App Groups") {
                            ForEach(signingStore.portalAppGroups) { group in
                                Toggle(
                                    isOn: Binding(
                                        get: { selectedAppGroupIDs.contains(group.applicationGroup) },
                                        set: { selected in
                                            if selected {
                                                selectedAppGroupIDs.insert(group.applicationGroup)
                                            } else {
                                                selectedAppGroupIDs.remove(group.applicationGroup)
                                            }
                                        }
                                    )
                                ) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(group.name)
                                        Text(group.identifier)
                                            .font(.caption2.monospaced())
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                    .navigationTitle("App Group Access")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Cancel") { showAppGroupAssignment = false }
                        }
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Save") {
                                guard let target = appGroupAssignmentTarget,
                                    let teamIdentifier = portalTeamIdentifier
                                else { showAppGroupAssignment = false; return }
                                let selected = signingStore.portalAppGroups.filter {
                                    selectedAppGroupIDs.contains($0.applicationGroup)
                                }
                                Task {
                                    _ = await signingStore.assignPortalAppGroups(
                                        selected, to: target, teamIdentifier: teamIdentifier)
                                }
                                showAppGroupAssignment = false
                            }
                            .disabled(signingStore.isRefreshingPortalUsage)
                        }
                    }
                }
            }
            .confirmationDialog(
                "Revoke this Apple development certificate?",
                isPresented: Binding(
                    get: { pendingPortalCertificateRevocation != nil },
                    set: { if !$0 { pendingPortalCertificateRevocation = nil } }),
                titleVisibility: .visible
            ) {
                Button("Revoke Certificate", role: .destructive) {
                    guard let certificate = pendingPortalCertificateRevocation,
                        let teamIdentifier = portalTeamIdentifier
                    else {
                        pendingPortalCertificateRevocation = nil
                        return
                    }
                    Task {
                        _ = await signingStore.revokePortalCertificate(
                            certificateID: certificate.certificateID,
                            serialNumber: certificate.serialNumber,
                            teamIdentifier: teamIdentifier)
                    }
                    pendingPortalCertificateRevocation = nil
                }
                Button("Cancel", role: .cancel) {
                    pendingPortalCertificateRevocation = nil
                }
            } message: {
                Text("Apple will revoke this certificate. Apps signed with it may no longer be refreshable. This action cannot be undone.")
            }
    }

    @ViewBuilder
    private var content: some View {
        ScrollView {
            LazyVStack(spacing: 14) {
                if signingStore.identities.isEmpty && signingStore.profiles.isEmpty {
                    EmptyStateView(
                        icon: "lock.shield",
                        title: "No certificates yet",
                        message:
                            "Import a .p12 certificate and its provisioning profile, or sign in with an Apple ID to let KagiStore obtain them for you."
                    )
                }
                if let notice = signingStore.importNotice {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(Theme.warning)
                        Text(notice)
                            .font(.footnote)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        Button {
                            signingStore.importNotice = nil
                        } label: {
                            Image(systemName: "xmark")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                    .cardStyle()
                }
                topActions
                lifecycleOverview
                accountSection
                identitiesSection
                unresolvedSigningPreferencesSection
                appIDQuotaCard
                portalCertificatesSection
                handoffSection
                profilesSection
            }
            .padding()
        }
    }

    /// The two things a person comes here to do, before any diagnostics.
    private var topActions: some View {
        VStack(spacing: 12) {
            topActionRow
            sessionExpiredBanner
        }
    }

    /// Apple refused the stored token, so the only useful action is signing in
    /// again — on the account that was refused, with the email already filled.
    @ViewBuilder
    private var sessionExpiredBanner: some View {
        if let expiredEmail = signingStore.expiredAppleAccountEmail {
            HStack(spacing: 12) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(Theme.warning)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Session Expired — Sign In Again")
                        .font(.subheadline.weight(.semibold))
                    Text(expiredEmail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                Button("Sign In") { showSignIn = true }
                    .font(.subheadline.weight(.semibold))
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("certificates.sessionExpired.signIn")
            }
            .padding(12)
            .background(
                Theme.warning.opacity(0.12),
                in: RoundedRectangle(cornerRadius: Theme.Radius.compactCard, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Theme.Radius.compactCard, style: .continuous)
                    .strokeBorder(Theme.warning.opacity(0.35), lineWidth: 1)
            )
            .accessibilityIdentifier("certificates.sessionExpired")
        }
    }

    private var topActionRow: some View {
        HStack(spacing: 12) {
            topActionCard(
                title: "Import .p12",
                subtitle: "Certificate and profile",
                systemImage: "lock.rotation",
                identifier: "certificates.importP12"
            ) {
                importSheetStartsWithZIP = false
                showImportSheet = true
            }
            topActionCard(
                title: "Apple ID",
                subtitle: signingStore.account?.displayEmail ?? "Request certificates",
                systemImage: "person.badge.key",
                identifier: "certificates.appleID"
            ) {
                showSignIn = true
            }
        }
    }

    private func topActionCard(
        title: LocalizedStringKey,
        subtitle: String,
        systemImage: String,
        identifier: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 8) {
                Image(systemName: systemImage)
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                    .frame(width: 36, height: 36)
                    .background(Theme.accentSoft, in: Circle())
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(
                Theme.cardBackground,
                in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(identifier)
    }

    /// Ten slots, the ones held, and when the next comes back. The arithmetic is
    /// `AppIDSlotBudget`'s; this only draws it.
    @ViewBuilder
    private var appIDQuotaCard: some View {
        if let report = appIDReport {
            appIDQuotaCard(report)
        } else {
            VStack(alignment: .leading, spacing: 10) {
                SectionHeader(title: "Free Apple ID App IDs")
                ProgressView()
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .cardStyle()
            .task { await refreshAppIDReport() }
        }
    }

    private func appIDQuotaCard(_ report: AppIDSlotReport) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "Free Apple ID App IDs")
            HStack(spacing: 6) {
                ForEach(0..<max(report.capacity, 1), id: \.self) { index in
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(index < report.occupied.count ? Theme.accent : Theme.quaternary)
                        .frame(height: 8)
                }
            }
            .accessibilityHidden(true)
            Text(report.summary)
                .font(.footnote)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(report.occupied) { slot in
                HStack(spacing: 8) {
                    Image(systemName: "app.badge.checkmark")
                        .font(.caption)
                        .foregroundStyle(Theme.accent)
                    Text(slot.identifier)
                        .font(.caption.monospaced())
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    Text("frees in \(slot.remainingDescription(at: report.at))")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            Text(
                "Counted from the bundle identifiers this device has signed, with the first-seen date standing in for Apple's registration date. The developer portal remains authoritative."
            )
            .font(.caption2)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)

            Divider()
            portalUsageRow
        }
        .cardStyle()
        .accessibilityIdentifier("certificates.appIDQuota")
        .task { await refreshAppIDReport() }
    }

    /// One read of the library, one write of the ledger, away from `body`.
    @MainActor
    private func refreshAppIDReport() async {
        let identifiers = libraryStore.entries.map(\.bundleIdentifier)
        let tracker = AppIDSlotTracker.shared
        let report = await Task.detached(priority: .utility) {
            tracker.ingest(bundleIdentifiers: identifiers)
            return tracker.report()
        }.value
        appIDReport = report
    }

    /// The portal's own count, when the user has asked it for one. This is the
    /// number that decides whether the next App ID registration will be refused.
    @ViewBuilder
    private var portalUsageRow: some View {
        if let busyUntil = signingStore.serviceBusyUntil {
            ApplePortalCooldownCard(until: busyUntil)
                .listRowInsets(EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12))
        }
        if signingStore.nativeAppleSession == nil {
            Text("Sign in with an Apple ID to read this team's App IDs from the portal.")
                .font(.caption2)
                .foregroundStyle(.secondary)
        } else {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    if let updated = signingStore.portalUsageUpdatedAt {
                        Text(
                            "\(signingStore.portalAppIDs.count) App IDs and \(signingStore.portalDevices.count) devices on the portal"
                        )
                        .font(.caption.weight(.medium))
                        Text("Read \(Theme.shortDate(updated))")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("Portal count not read yet")
                            .font(.caption.weight(.medium))
                    }
                    if let error = signingStore.portalUsageError {
                        Text(error)
                            .font(.caption2)
                            .foregroundStyle(Theme.warning)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 8)
                if signingStore.isRefreshingPortalUsage {
                    ProgressView()
                } else {
                    Button("Refresh") {
                        Task { await refreshPortalUsage() }
                    }
                    .font(.caption.weight(.semibold))
                    .disabled(portalTeamIdentifier == nil)
                    .accessibilityIdentifier("certificates.appIDQuota.refresh")
                }
            }
            if !signingStore.portalAppIDs.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Registered App IDs")
                        .font(.caption.weight(.semibold))
                    ForEach(signingStore.portalAppIDs) { appID in
                        HStack(alignment: .center, spacing: 8) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(appID.name)
                                    .font(.caption)
                                    .lineLimit(1)
                                Text(appID.identifier)
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                            }
                            Spacer(minLength: 4)
                            Button(role: .destructive) {
                                pendingPortalAppIDRemoval = appID
                            } label: {
                                Image(systemName: "trash")
                                    .font(.caption)
                            }
                            .buttonStyle(.borderless)
                            .disabled(signingStore.isRefreshingPortalUsage)
                            .accessibilityLabel("Delete App ID \(appID.identifier)")
                        }
                    }
                }
                .accessibilityIdentifier("certificates.appID.inventory")
            }
            if let portalTeamIdentifier {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("App Groups")
                            .font(.caption.weight(.semibold))
                        Spacer()
                        Text("\(signingStore.portalAppGroups.count)")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    TextField("group.com.example.shared", text: $portalAppGroupIdentifier)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.caption.monospaced())
                        .accessibilityIdentifier("certificates.appGroups.identifier")
                    TextField("Display name", text: $portalAppGroupName)
                        .font(.caption)
                        .accessibilityIdentifier("certificates.appGroups.name")
                    Button {
                        let identifier = portalAppGroupIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !identifier.isEmpty, !isCreatingPortalAppGroup else { return }
                        isCreatingPortalAppGroup = true
                        Task {
                            _ = await signingStore.createPortalAppGroup(
                                identifier: identifier,
                                name: portalAppGroupName.isEmpty ? identifier : portalAppGroupName,
                                teamIdentifier: portalTeamIdentifier)
                            isCreatingPortalAppGroup = false
                            if signingStore.portalUsageError == nil {
                                portalAppGroupIdentifier = ""
                                portalAppGroupName = ""
                            }
                        }
                    } label: {
                        HStack(spacing: 6) {
                            if isCreatingPortalAppGroup { ProgressView().controlSize(.small) }
                            Text(isCreatingPortalAppGroup ? "Adding App Group…" : "Add App Group")
                        }
                        .font(.caption.weight(.semibold))
                    }
                    .disabled(
                        isCreatingPortalAppGroup || signingStore.isRefreshingPortalUsage
                            || portalAppGroupIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    )
                    .accessibilityIdentifier("certificates.appGroups.add")
                    if signingStore.portalAppGroups.isEmpty {
                        Text("No App Groups are registered on the selected team.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(signingStore.portalAppGroups) { group in
                            HStack(spacing: 8) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(group.name)
                                        .font(.caption)
                                    Text(group.identifier)
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(.secondary)
                                        .textSelection(.enabled)
                                }
                                Spacer(minLength: 4)
                                Button {
                                    pendingPortalAppGroupRename = group
                                    portalAppGroupRenameName = group.name
                                } label: {
                                    Image(systemName: "pencil")
                                        .font(.caption)
                                }
                                .buttonStyle(.borderless)
                                .accessibilityLabel("Rename App Group \(group.identifier)")
                                Button(role: .destructive) {
                                    pendingPortalAppGroupRemoval = group
                                } label: {
                                    Image(systemName: "trash")
                                        .font(.caption)
                                }
                                .buttonStyle(.borderless)
                                .accessibilityLabel("Delete App Group \(group.identifier)")
                            }
                        }
                    }
                    if !signingStore.portalAppIDs.isEmpty {
                        Menu {
                            ForEach(signingStore.portalAppIDs) { appID in
                                Button(appID.identifier) {
                                    guard !isLoadingAppGroupAssignment else { return }
                                    isLoadingAppGroupAssignment = true
                                    Task {
                                        let assigned = await signingStore.portalAppGroupAssignments(
                                            for: appID, teamIdentifier: portalTeamIdentifier)
                                        isLoadingAppGroupAssignment = false
                                        guard let assigned else { return }
                                        selectedAppGroupIDs = Set(
                                            signingStore.portalAppGroups
                                                .filter { assigned.contains($0.identifier) }
                                                .map(\.applicationGroup))
                                        appGroupAssignmentTarget = appID
                                        showAppGroupAssignment = true
                                    }
                                }
                            }
                        } label: {
                            Label("Assign groups to App ID…", systemImage: "rectangle.3.group")
                                .font(.caption.weight(.semibold))
                        }
                        .disabled(signingStore.isRefreshingPortalUsage || isLoadingAppGroupAssignment)
                        .accessibilityIdentifier("certificates.appGroups.assign")
                    }
                }
                .accessibilityIdentifier("certificates.appGroups.inventory")
            }
            if let portalTeamIdentifier {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Apple certificate")
                        .font(.caption.weight(.semibold))
                    Button {
                        Task {
                            _ = await signingStore.issueDevelopmentCertificateForActiveTeam()
                        }
                    } label: {
                        HStack(spacing: 6) {
                            if signingStore.isIssuingDevelopmentCertificate {
                                ProgressView().controlSize(.small)
                            }
                            Text(
                                signingStore.isIssuingDevelopmentCertificate
                                    ? "Requesting certificate…"
                                    : (signingStore.pendingCertificateRequest?.submissionAttempted == true
                                        ? "Check certificate status"
                                        : "Issue certificate automatically"))
                        }
                        .font(.caption.weight(.semibold))
                    }
                    .disabled(signingStore.isIssuingDevelopmentCertificate)
                    .accessibilityIdentifier("certificates.csr.issueAutomatically")
                    if signingStore.pendingCertificateRequest == nil {
                        Button {
                            var createdRequest: CertificateIssuer.PendingRequest?
                            do {
                                let request = try CertificateIssuer.makeRequest(
                                    commonName: "Apple Development",
                                    teamIdentifier: portalTeamIdentifier)
                                createdRequest = request
                                try signingStore.savePendingCertificateRequest(request)
                                exportedCertificateRequest = ExportedCertificateRequestDocument(
                                    data: CertificateIssuer.pemEncodedRequest(request))
                            } catch {
                                if let createdRequest {
                                    try? KeychainPrivateKeyStore.deleteGeneratedKey(
                                        applicationTag: createdRequest.keychainApplicationTag)
                                }
                                signingStore.lastError =
                                    "Could not create a certificate request: " + error.localizedDescription
                            }
                        } label: {
                            Label("Create and export CSR", systemImage: "key.horizontal")
                                .font(.caption.weight(.semibold))
                        }
                        .accessibilityIdentifier("certificates.csr.create")
                    } else {
                        Text(
                            signingStore.pendingCertificateRequest?.submissionAttempted == true
                                ? "This request may already have reached Apple. KagiStore will check the certificate inventory without submitting a duplicate request."
                                : "A certificate request is saved on this device. KagiStore can submit it automatically, or you can export the PEM request and complete issuance on Apple's website."
                        )
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        Button {
                            if let request = signingStore.pendingCertificateRequest {
                                exportedCertificateRequest = ExportedCertificateRequestDocument(
                                    data: CertificateIssuer.pemEncodedRequest(request))
                            }
                        } label: {
                            Label("Export CSR again", systemImage: "square.and.arrow.up")
                                .font(.caption.weight(.semibold))
                        }
                        .accessibilityIdentifier("certificates.csr.exportAgain")
                        Button {
                            isImportingIssuedCertificate = true
                        } label: {
                            Label("Import issued certificate", systemImage: "square.and.arrow.down")
                                .font(.caption.weight(.semibold))
                        }
                        .accessibilityIdentifier("certificates.csr.import")
                        if signingStore.pendingCertificateRequest?.submissionAttempted != true {
                            Button {
                                do {
                                    try signingStore.markPendingCertificateRequestSubmittedManually()
                                } catch {
                                    signingStore.lastError = error.localizedDescription
                                }
                            } label: {
                                Label("I submitted this CSR on Apple's website", systemImage: "checkmark.circle")
                                    .font(.caption.weight(.medium))
                            }
                            .accessibilityIdentifier("certificates.csr.markSubmitted")
                        }
                        Button(role: .destructive) {
                            signingStore.clearPendingCertificateRequest(discardPrivateKey: true)
                        } label: {
                            Label("Discard request", systemImage: "trash")
                                .font(.caption.weight(.medium))
                        }
                        .accessibilityIdentifier("certificates.csr.discard")
                    }
                    Divider()
                    Text("Request a development profile")
                        .font(.caption.weight(.semibold))
                    TextField("App bundle identifier", text: $profileBundleIdentifier)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.caption.monospaced())
                        .accessibilityIdentifier("certificates.profile.bundleIdentifier")
                    Button {
                        let bundleID = profileBundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !bundleID.isEmpty, !isRegisteringAppID else { return }
                        isRegisteringAppID = true
                        Task {
                            _ = await signingStore.registerPortalAppID(
                                bundleIdentifier: bundleID,
                                displayName: bundleID,
                                teamIdentifier: portalTeamIdentifier)
                            isRegisteringAppID = false
                        }
                    } label: {
                        HStack(spacing: 6) {
                            if isRegisteringAppID { ProgressView().controlSize(.small) }
                            Text(isRegisteringAppID ? "Registering…" : "Register App ID")
                        }
                        .font(.caption.weight(.semibold))
                    }
                    .disabled(
                        isRegisteringAppID || isProvisioningProfile
                            || profileBundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    )
                    .accessibilityIdentifier("certificates.appID.register")
                    Button {
                        let bundleID = profileBundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !bundleID.isEmpty, !isProvisioningProfile else { return }
                        isProvisioningProfile = true
                        Task {
                            _ = await signingStore.provisionDevelopmentProfile(
                                bundleIdentifier: bundleID,
                                displayName: bundleID,
                                teamIdentifier: portalTeamIdentifier)
                            isProvisioningProfile = false
                        }
                    } label: {
                        HStack(spacing: 6) {
                            if isProvisioningProfile { ProgressView().controlSize(.small) }
                            Text(isProvisioningProfile ? "Requesting…" : "Download profile")
                        }
                        .font(.caption.weight(.semibold))
                    }
                    .disabled(
                        isProvisioningProfile || isRegisteringAppID
                            || profileBundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    )
                    .accessibilityIdentifier("certificates.profile.request")
                }
            } else {
                Text("Verify a Developer Program Team ID for the active native Apple Account before requesting a profile.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// Parses either a DER certificate or a PEM certificate chain.
    /// The first certificate is treated as the leaf; remaining certificates
    /// are preserved as the chain supplied by the Apple portal download.
    private static func parseCertificateFile(_ data: Data) throws -> [Data] {
        guard !data.isEmpty, data.count <= 8 * PKCS12Identity.maximumImportSize else {
            throw StoreError.preconditionFailed("The certificate file is empty or exceeds the safe size limit.")
        }
        if let text = String(data: data, encoding: .ascii),
            text.contains("-----BEGIN CERTIFICATE-----")
        {
            let marker = "-----BEGIN CERTIFICATE-----"
            let endMarker = "-----END CERTIFICATE-----"
            var remainder = text[...]
            var certificates: [Data] = []
            while let start = remainder.range(of: marker),
                let end = remainder.range(of: endMarker, range: start.upperBound..<remainder.endIndex)
            {
                let encoded = remainder[start.upperBound..<end.lowerBound]
                    .filter { !$0.isWhitespace }
                guard let der = Data(base64Encoded: String(encoded)),
                    !der.isEmpty,
                    der.count <= PKCS12Identity.maximumImportSize
                else {
                    throw StoreError.preconditionFailed("The PEM certificate contains invalid base64 data.")
                }
                certificates.append(der)
                remainder = remainder[end.upperBound...]
                guard certificates.count <= 8 else {
                    throw StoreError.preconditionFailed("The certificate chain contains too many certificates.")
                }
            }
            guard !certificates.isEmpty else {
                throw StoreError.preconditionFailed("The PEM file contains no complete certificate block.")
            }
            return certificates
        }
        return [data]
    }

    /// The team a portal read would use: the selected account's preferred team.
    private var portalTeamIdentifier: String? {
        guard let session = signingStore.nativeAppleSession else { return nil }
        return signingStore.nativeAppleTeamIdentifier(for: session)
    }

    @MainActor
    private func refreshPortalUsage() async {
        guard let team = portalTeamIdentifier else { return }
        await signingStore.refreshDeveloperPortalUsage(teamIdentifier: team)
    }

    private var selectedIdentity: PKCS12Identity? {
        guard let reference = selectedIdentityReference else { return nil }
        return signingStore.identities.first { $0.stableReference == reference }
    }

    /// Taking a certificate to another Mac or phone: the .p12 leaves through the
    /// same re-encrypting exporter the row menu uses, so the password is never
    /// the one it was imported with.
    private var handoffSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "Export / Handoff")
            if let identity = selectedIdentity {
                Text(identity.label)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                HStack(spacing: 12) {
                    Button {
                        exportIdentity(identity)
                    } label: {
                        Label("Export .p12", systemImage: "square.and.arrow.up")
                            .font(.subheadline.weight(.medium))
                    }
                    .buttonStyle(.plain)
                    Button {
                        UIPasteboard.general.string =
                            certificateFingerprint(identity.certificateDER)
                    } label: {
                        Label("Copy fingerprint", systemImage: "doc.on.doc")
                            .font(.subheadline.weight(.medium))
                    }
                    .buttonStyle(.plain)
                    Spacer(minLength: 0)
                }
            } else {
                Text("Select a certificate above to export it or copy its fingerprint.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .cardStyle()
    }

    private var lifecycleOverview: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "Lifecycle dashboard")
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                lifecycleCountCard(
                    title: "Certificates · 7 days",
                    count: signingStore.identities.filter { identity in
                        identity.notAfter.map {
                            CertificateProfileLifecycle.expiryForecast(expiration: $0) == .within7Days
                        } ?? false
                    }.count,
                    systemImage: "clock.badge.exclamationmark")
                lifecycleCountCard(
                    title: "Profiles · 7 days",
                    count: signingStore.profiles.filter {
                        CertificateProfileLifecycle.expiryForecast(expiration: $0.expirationDate)
                            == .within7Days
                    }.count,
                    systemImage: "doc.badge.clock")
                lifecycleCountCard(
                    title: "Certificates unusable",
                    count: signingStore.identities.filter { !identityStatus($0).isUsable }.count,
                    systemImage: "xmark.shield")
                lifecycleCountCard(
                    title: "Profiles not ready",
                    count: signingStore.profiles.filter { !profileStatus($0).isUsable }.count,
                    systemImage: "exclamationmark.shield")
            }
            Text(
                "Expiry forecasts use parsed dates from the currently imported certificate and profile records. Verified revocation is shown only when a fresh, fingerprint-bound OCSP result exists; no result does not mean ‘not revoked.’"
            )
            .font(.caption)
            .foregroundStyle(.secondary)
            Text(
                "Expiry affects future signing readiness; it does not by itself stop an app already installed. Library records and saved preferences do not retain profile UUID-to-package assignments, so no package or saved-profile impact is inferred from display names or old expiry dates. Profile revocation is not inferred without trusted evidence."
            )
            .font(.caption)
            .foregroundStyle(.secondary)
            Text(
                "The dashboard never substitutes the main app profile for an extension. Assign each nested bundle explicitly in Signing Studio; the production signing checks still decide authorization."
            )
            .font(.caption)
            .foregroundStyle(.secondary)
            Text(
                "Apple account sessions remain separate from imported certificates. Certificates are identified by SHA-256 fingerprint, not the currently selected account."
            )
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .cardStyle()
    }

    private func lifecycleCountCard(
        title: String,
        count: Int,
        systemImage: String
    ) -> some View {
        HStack(spacing: 8) {
            Image(systemName: systemImage).foregroundStyle(count == 0 ? Theme.success : Theme.warning)
            VStack(alignment: .leading, spacing: 2) {
                Text("\(count)").font(.headline.monospacedDigit())
                Text(title).font(.caption2).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(9)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 10))
    }

    private func identityStatus(
        _ identity: PKCS12Identity,
        now: Date = Date()
    ) -> CertificateProfileLifecycle.CertificateStatus {
        CertificateProfileLifecycle.certificateStatus(
            CertificateProfileLifecycle.IdentityEvidence(identity: identity),
            revocation: signingStore.revocation[identity.stableReference],
            certificateDER: identity.certificateDER,
            now: now)
    }

    private func profileStatus(
        _ profile: ProvisioningProfile,
        now: Date = Date()
    ) -> CertificateProfileLifecycle.ProfileStatus {
        CertificateProfileLifecycle.profileStatus(profile, now: now)
    }

    private func passesFilter(
        _ filter: LifecycleFilter,
        isUsable: Bool,
        isExpired: Bool,
        isUnverified: Bool = false,
        statusCode: String,
        expiryForecast: CertificateProfileLifecycle.ExpiryForecast
    ) -> Bool {
        switch filter {
        case .all: true
        case .actionNeeded: !isUsable
        case .usable: isUsable
        case .expired: isExpired
        case .notYetValid: statusCode == "notYetValid"
        case .invalid: statusCode == "invalid"
        case .missingPrivateKey: statusCode == "missingPrivateKey"
        case .unsupported: statusCode == "unsupportedKey" || statusCode == "unsupported"
        case .revocationUnknown: statusCode == "revocationUnknown"
        case .revoked: statusCode == "revoked"
        case .within7Days: expiryForecast == .within7Days
        case .within30Days: expiryForecast == .within30Days
        case .within90Days: expiryForecast == .within90Days
        case .unverified: isUnverified
        }
    }

    private var visibleIdentities: [PKCS12Identity] {
        let now = Date()
        return signingStore.identities.filter { identity in
            let status = identityStatus(identity, now: now)
            let matchesTeam =
                teamQuery.isEmpty
                || (identity.teamIdentifier ?? "").localizedCaseInsensitiveContains(teamQuery)
            let forecast =
                identity.notAfter.map {
                    CertificateProfileLifecycle.expiryForecast(expiration: $0, now: now)
                } ?? .beyond90Days
            return matchesTeam
                && passesFilter(
                    identityFilter, isUsable: status.isUsable,
                    isExpired: status == .expired,
                    statusCode: status.rawValue,
                    expiryForecast: forecast)
        }.sorted { lhs, rhs in
            switch lifecycleSort {
            case .expiration:
                if lhs.notAfter != rhs.notAfter {
                    return (lhs.notAfter ?? .distantFuture) < (rhs.notAfter ?? .distantFuture)
                }
            case .status:
                if identityStatus(lhs, now: now) != identityStatus(rhs, now: now) {
                    return identityStatus(lhs, now: now).rawValue < identityStatus(rhs, now: now).rawValue
                }
            case .team:
                let left = lhs.teamIdentifier ?? ""
                let right = rhs.teamIdentifier ?? ""
                if left != right { return left.localizedStandardCompare(right) == .orderedAscending }
            }
            return lhs.stableReference < rhs.stableReference
        }
    }

    private var visibleProfiles: [ProvisioningProfile] {
        let now = Date()
        return signingStore.profiles.filter { profile in
            let status = profileStatus(profile, now: now)
            let teams = (profile.teamIdentifiers + [profile.teamName].compactMap { $0 })
                .joined(separator: " ")
            let matchesTeam = teamQuery.isEmpty || teams.localizedCaseInsensitiveContains(teamQuery)
            let forecast = CertificateProfileLifecycle.expiryForecast(
                expiration: profile.expirationDate, now: now)
            return matchesTeam
                && passesFilter(
                    profileFilter, isUsable: status.isUsable,
                    isExpired: status == .expired,
                    isUnverified: status == .unverified,
                    statusCode: status.rawValue,
                    expiryForecast: forecast)
        }.sorted { lhs, rhs in
            switch lifecycleSort {
            case .expiration:
                if lhs.expirationDate != rhs.expirationDate {
                    return lhs.expirationDate < rhs.expirationDate
                }
            case .status:
                if profileStatus(lhs, now: now) != profileStatus(rhs, now: now) {
                    return profileStatus(lhs, now: now).rawValue < profileStatus(rhs, now: now).rawValue
                }
            case .team:
                let left = lhs.teamIdentifiers.sorted().joined(separator: ",")
                let right = rhs.teamIdentifiers.sorted().joined(separator: ",")
                if left != right { return left.localizedStandardCompare(right) == .orderedAscending }
            }
            return lhs.uuid < rhs.uuid
        }
    }

    private func lifecycleStatusColor(_ title: String, usable: Bool) -> Color {
        if usable {
            return title.contains("within") ? Theme.warning : Theme.success
        }
        if title.localizedCaseInsensitiveContains("unverified")
            || title.localizedCaseInsensitiveContains("not yet")
            || title.localizedCaseInsensitiveContains("revocation")
        {
            return Theme.warning
        }
        return Theme.danger
    }

    @ViewBuilder
    private var accountSection: some View {
        SectionHeader(title: "Account")
        if let account = signingStore.account {
            HStack {
                Image(systemName: "person.crop.circle.fill")
                    .font(.title)
                    .foregroundStyle(Theme.accent)
                VStack(alignment: .leading) {
                    Text(account.displayEmail)
                        .font(.subheadline.weight(.medium))
                    Text(account.isPremiumAccount ? "Premium account" : "Standard account")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if signingStore.accounts.count > 1 {
                    Menu {
                        ForEach(signingStore.accounts, id: \.appleIDEmail) { candidate in
                            Button {
                                signingStore.switchAccount(to: candidate)
                            } label: {
                                if candidate.appleIDEmail == signingStore.activeAccountID {
                                    Label(candidate.displayEmail, systemImage: "checkmark")
                                } else {
                                    Text(candidate.displayEmail)
                                }
                            }
                        }
                    } label: {
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityLabel("Switch account")
                }
                Button("Sign out") {
                    signingStore.signOut()
                }
                .font(.subheadline)
            }
            .cardStyle()
        } else {
            Button {
                showSignIn = true
            } label: {
                HStack {
                    Image(systemName: "person.badge.key")
                        .foregroundStyle(Theme.accent)
                    Text("Sign in with Apple ID")
                        .font(.subheadline.weight(.medium))
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
                .cardStyle()
            }
            .buttonStyle(.plain)
        }
    }

    /// Explicitly surfaces exact-fingerprint preferences whose certificate is
    /// no longer installed. A replacement is never inferred from label/team:
    /// the user must choose the new identity for each affected app.
    @ViewBuilder
    private var unresolvedSigningPreferencesSection: some View {
        let availableReferences = Set(signingStore.identities.map(\.stableReference))
        let unresolved = settingsStore.configuration.signingIdentityReferencesByBundleIdentifier
            .filter { !availableReferences.contains($0.value) }
            .sorted { $0.key.localizedStandardCompare($1.key) == .orderedAscending }

        if !unresolved.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                SectionHeader(title: "Unresolved Signing Preferences")
                Text(
                    "These apps still point to certificates that are no longer stored. Choose a replacement explicitly, or clear the preference. KagiStore will not silently switch certificates."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                ForEach(unresolved.keys.sorted(), id: \.self) { bundleIdentifier in
                    let oldReference = unresolved[bundleIdentifier] ?? ""
                    VStack(alignment: .leading, spacing: 6) {
                        Text(bundleIdentifier)
                            .font(.subheadline.weight(.medium))
                            .textSelection(.enabled)
                        Text("Previous certificate · \(oldReference.prefix(12))…")
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                        Picker(
                            "Replacement certificate",
                            selection: Binding(
                                get: { "" },
                                set: { replacement in
                                    do {
                                        try settingsStore.setPinnedSigningIdentityReference(
                                            replacement == "clear" ? nil : replacement,
                                            for: bundleIdentifier)
                                    } catch {
                                        signingStore.lastError =
                                            "Could not update the saved signing preference: \(error.localizedDescription)"
                                    }
                                }
                            )
                        ) {
                            Text("Choose an action").tag("")
                            ForEach(signingStore.identities, id: \.stableReference) { identity in
                                Text("\(identity.label) · \(identity.stableReference.prefix(10))")
                                    .tag(identity.stableReference)
                            }
                            Text("Clear saved preference").tag("clear")
                        }
                        .pickerStyle(.menu)
                    }
                    .padding(.vertical, 4)
                }
            }
            .cardStyle()
            .accessibilityIdentifier("certificates.unresolvedSigningPreferences")
        }
    }

    private var identitiesSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: "Certificates")
            lifecycleControls(filter: $identityFilter)
            teamFilterField
            if signingStore.identities.isEmpty {
                Text("None imported")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .cardStyle()
            } else if visibleIdentities.isEmpty {
                Text("No certificates match this filter. Change the filter or import another identity.")
                    .font(.subheadline).foregroundStyle(.secondary).cardStyle()
            }
            ForEach(visibleIdentities, id: \.stableReference) { identity in
                let status = identityStatus(identity)
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Image(systemName: status.isUsable ? "checkmark.shield" : "xmark.shield")
                            .foregroundStyle(lifecycleStatusColor(status.title, usable: status.isUsable))
                        Text(identity.label)
                            .font(.subheadline.weight(.medium))
                            .lineLimit(1)
                        Spacer()
                        Button {
                            selectedIdentityReference =
                                selectedIdentityReference == identity.stableReference
                                ? nil : identity.stableReference
                        } label: {
                            Text(
                                selectedIdentityReference == identity.stableReference
                                    ? "Selected" : "Use"
                            )
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(
                                selectedIdentityReference == identity.stableReference
                                    ? Theme.accent : .secondary
                            )
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(
                                selectedIdentityReference == identity.stableReference
                                    ? Theme.accentSoft : Color.clear,
                                in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("certificates.select.\(identity.stableReference)")
                        Menu {
                            Button("Export .p12", systemImage: "square.and.arrow.up") {
                                exportIdentity(identity)
                            }
                            Button("Remove certificate", systemImage: "trash", role: .destructive) {
                                pendingIdentityRemoval = identity.stableReference
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .accessibilityLabel("Certificate actions")
                        StatusPill(
                            text: status.title,
                            color: lifecycleStatusColor(status.title, usable: status.isUsable))
                    }
                    Text(
                        identity.commonName
                            ?? identity.teamIdentifier
                            ?? "certificate \(identity.label)"
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    // The four facts a signer checks before choosing an
                    // identity, in the order they are checked.
                    HStack(spacing: 6) {
                        StatusPill(
                            text: status.isUsable ? "Valid" : "Revoked",
                            color: status.isUsable ? Theme.success : Theme.danger)
                        if let team = identity.teamIdentifier {
                            tagPill(team)
                        }
                        if let notAfter = identity.notAfter {
                            tagPill(expiryRemainingLabel(notAfter))
                        }
                        if identity.certificateKeyMatchVerified == false {
                            tagPill("Key mismatch")
                        }
                        Spacer(minLength: 0)
                    }
                    LabeledContent(
                        "Certificate/private-key association",
                        value: identity.certificateKeyMatchVerified
                            ? "Cryptographically matched" : "Not verified"
                    )
                    .font(.caption)
                    LabeledContent("Signing key", value: signingKeyDescription(identity.signingKeyStatus))
                        .font(.caption)
                    if let notAfter = identity.notAfter {
                        Text(
                            "Expires \(notAfter.formatted(date: .abbreviated, time: .shortened)) · \(expiryRemainingLabel(notAfter)) · \(CertificateProfileLifecycle.expiryForecast(expiration: notAfter).title)"
                        )
                        .font(.caption)
                        .foregroundStyle(status.isUsable ? Theme.warning : .secondary)
                    }
                    let linkedProfiles = signingStore.profiles.filter { profile in
                        CertificateProfileLifecycle.relationship(
                            identity: CertificateProfileLifecycle.IdentityEvidence(identity: identity),
                            profile: profile,
                            revocation: signingStore.revocation[identity.stableReference],
                            certificateDER: identity.certificateDER) == .authorized
                    }
                    let preferenceBundles = CertificateProfileLifecycle.configuredBundles(
                        referencing: identity.stableReference,
                        referencesByBundleIdentifier: settingsStore.configuration.signingIdentityReferencesByBundleIdentifier)
                    if !preferenceBundles.isEmpty {
                        VStack(alignment: .leading, spacing: 2) {
                            Label(
                                "Exact-fingerprint saved signing preferences: \(preferenceBundles.count)",
                                systemImage: "arrow.trianglehead.2.clockwise.rotate.90"
                            )
                            .font(.caption.weight(.medium))
                            Text(
                                preferenceBundles.prefix(4).joined(separator: ", ")
                                    + (preferenceBundles.count > 4 ? ", …" : "")
                            )
                            .font(.caption2).foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            Text(
                                "These are preference references, not proof that a saved package currently uses this identity. Signing eligibility is recomputed when signing starts."
                            )
                            .font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                    if !linkedProfiles.isEmpty {
                        Label("Verified certificate/team fingerprint match in \(linkedProfiles.count) profile(s)", systemImage: "link")
                            .font(.caption)
                            .foregroundStyle(Theme.success)
                    }
                    if let assessment = identityAssessment(for: identity) {
                        LabeledContent("Local identity status", value: assessment.state.title)
                            .font(.caption)
                        ForEach(assessment.findings) { finding in
                            VStack(alignment: .leading, spacing: 2) {
                                Label(
                                    finding.message,
                                    systemImage: finding.severity == .blocking
                                        ? "xmark.octagon.fill" : "exclamationmark.triangle.fill"
                                )
                                .font(.caption)
                                .foregroundStyle(finding.severity == .blocking ? Theme.danger : Theme.warning)
                                Text(finding.recovery)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    DisclosureGroup("Certificate inspection") {
                        LabeledContent("Team ID", value: identity.teamIdentifier ?? "Unavailable")
                        if let notBefore = identity.notBefore {
                            LabeledContent("Valid from", value: notBefore.formatted(date: .abbreviated, time: .shortened))
                        }
                        if let notAfter = identity.notAfter {
                            LabeledContent("Valid until", value: notAfter.formatted(date: .abbreviated, time: .shortened))
                        }
                        LabeledContent("Serial", value: identity.serialNumber.map { String(format: "%02x", $0) }.joined())
                        LabeledContent("Certificate SHA-256", value: certificateFingerprint(identity.certificateDER))
                            .textSelection(.enabled)
                        Text("Private key and PKCS#12 credentials are never shown in this inspector.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .font(.caption)
                    if let status = signingStore.revocation[identity.stableReference] {
                        revocationRow(status, identity: identity)
                    }
                }
                .cardStyle()
            }

            Button {
                Task { await signingStore.checkRevocation() }
            } label: {
                if signingStore.checkingRevocation {
                    ProgressView()
                } else {
                    Label("Check revocation", systemImage: "arrow.triangle.2.circlepath")
                        .font(.subheadline.weight(.medium))
                }
            }
            .buttonStyle(.plain)
            .disabled(signingStore.identities.isEmpty || signingStore.checkingRevocation)
        }
    }

    private func tagPill(_ text: String) -> some View {
        Text(text)
            .font(.caption2.weight(.medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(Theme.cardElevated, in: Capsule())
    }

    private func lifecycleControls(filter: Binding<LifecycleFilter>) -> some View {
        HStack {
            Picker("Filter", selection: filter) {
                ForEach(LifecycleFilter.allCases) { value in
                    Text(value.rawValue).tag(value)
                }
            }
            .pickerStyle(.menu)
            Picker("Sort", selection: $lifecycleSort) {
                ForEach(LifecycleSort.allCases) { value in
                    Text(value.rawValue).tag(value)
                }
            }
            .pickerStyle(.menu)
            Spacer(minLength: 0)
        }
        .font(.caption)
    }

    private var teamFilterField: some View {
        TextField("Filter by team ID or team name", text: $teamQuery)
            .font(.caption)
            .textInputAutocapitalization(.characters)
            .autocorrectionDisabled()
            .accessibilityLabel("Filter certificates and profiles by team")
    }

    private func identityAssessment(for selected: PKCS12Identity) -> SigningIdentityAssessment? {
        let inputs = SigningPreparationDiagnostics.identityInputs(signingStore.identities)
        return SigningPreparationDiagnostics.assessIdentities(inputs)
            .first { $0.id == selected.stableReference }
    }

    private func signingKeyDescription(_ status: PKCS12Identity.SigningKeyStatus) -> String {
        switch status {
        case .available(let algorithm): "Available (\(algorithm))"
        case .unavailable: "Unavailable"
        case .unsupported: "Unsupported by the signing backend"
        }
    }

    private func certificateFingerprint(_ der: Data) -> String {
        SHA256.hash(data: der).map { String(format: "%02x", $0) }.joined()
    }

    @ViewBuilder
    private func revocationRow(_ status: RevocationStatus, identity: PKCS12Identity) -> some View {
        switch status.state {
        case .valid where status.isFreshVerifiedGood(for: identity.certificateDER):
            Label("OCSP: good (fresh, verified)", systemImage: "checkmark.seal")
                .font(.caption)
                .foregroundStyle(Theme.success)
        case .revoked where status.isFreshVerifiedRevoked(for: identity.certificateDER):
            VStack(alignment: .leading, spacing: 2) {
                Label("OCSP: revoked (fresh, verified)", systemImage: "xmark.octagon.fill")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(Theme.danger)
                if let date = status.revokedAt {
                    Text("Revoked \(date.formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                if let reason = RevocationStatus.reasonName(status.reason) {
                    Text(reason)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        case .valid, .revoked:
            Label("OCSP response is stale, unbound, or unverified; revocation status is unknown.", systemImage: "questionmark.shield")
                .font(.caption)
                .foregroundStyle(Theme.warning)
        case .unknown:
            Label("OCSP: unknown", systemImage: "questionmark.circle")
                .font(.caption)
                .foregroundStyle(.secondary)
        case .couldntCheck:
            Label(
                status.detail ?? "OCSP: could not check",
                systemImage: "exclamationmark.triangle"
            )
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(2)
        }
    }

    /// Hands the stored `.p12` bytes of one identity to the export surface.
    private func exportIdentity(_ identity: PKCS12Identity) {
        guard
            let stored = signingStore.exportableCertificate(
                for: identity.stableReference),
            !stored.p12.isEmpty
        else {
            signingStore.lastError = "The stored certificate bytes are unavailable for export."
            return
        }
        pendingExportP12 = stored.p12
        pendingExportPassword = stored.password
    }

    @ViewBuilder
    private var portalCertificatesSection: some View {
        if signingStore.nativeAppleSession != nil {
            VStack(alignment: .leading, spacing: 8) {
                SectionHeader(title: "Apple development certificates")
                Text("Certificates currently registered with the selected Developer Portal team.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if signingStore.portalCertificates.isEmpty {
                    Text(
                        signingStore.portalUsageUpdatedAt == nil
                            ? "Refresh the portal inventory to check for existing certificates."
                            : "No development certificates were returned for this team."
                    )
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .cardStyle()
                }
                ForEach(signingStore.portalCertificates) { certificate in
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "checkmark.seal")
                            .foregroundStyle(Theme.accent)
                            .padding(.top, 2)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(certificate.name)
                                .font(.subheadline.weight(.medium))
                                .lineLimit(1)
                            Text(
                                [
                                    certificate.platform,
                                    certificate.status,
                                    certificate.serialNumber.map { "Serial \($0)" } ?? "Serial unavailable",
                                ].joined(separator: " · ")
                            )
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            if let expiration = certificate.expirationDate {
                                Text("Expires \(expiration.formatted(date: .abbreviated, time: .shortened))")
                                    .font(.caption2)
                                    .foregroundStyle(expiration > Date() ? Theme.warning : Theme.danger)
                            }
                        }
                        Spacer(minLength: 4)
                        Button(role: .destructive) {
                            pendingPortalCertificateRevocation = certificate
                        } label: {
                            Image(systemName: "trash")
                                .font(.caption)
                        }
                        .buttonStyle(.borderless)
                        .disabled(
                            signingStore.isRefreshingPortalUsage
                                || portalTeamIdentifier == nil
                        )
                        .accessibilityLabel("Revoke certificate \(certificate.name)")
                    }
                    .padding(10)
                    .background(
                        Theme.cardBackground,
                        in: RoundedRectangle(cornerRadius: Theme.Radius.compactCard, style: .continuous))
                }
            }
            .cardStyle()
            .accessibilityIdentifier("certificates.portalCertificates")
        }
    }

    private var profilesSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: "Provisioning profiles")
            lifecycleControls(filter: $profileFilter)
            teamFilterField
            if signingStore.profiles.isEmpty {
                Text("None imported. Import a profile file or retrieve one through the selected Apple Developer account.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .cardStyle()
            } else if visibleProfiles.isEmpty {
                Text("No profiles match this filter. Change the filter or import another profile.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .cardStyle()
            }
            ForEach(Array(visibleProfiles.enumerated()), id: \.offset) { item in
                profileCard(item.element)
            }
        }
    }

    @ViewBuilder
    private func profileCard(_ profile: ProvisioningProfile) -> some View {
        let status = profileStatus(profile)
        let exactIdentityMatches = signingStore.identities.filter { identity in
            profile.developerCertificates.contains(identity.certificateDER)
        }
        let authorizedIdentities = exactIdentityMatches.filter { identity in
            CertificateProfileLifecycle.relationship(
                identity: CertificateProfileLifecycle.IdentityEvidence(identity: identity),
                profile: profile,
                revocation: signingStore.revocation[identity.stableReference],
                certificateDER: identity.certificateDER) == .authorized
        }
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(systemName: "doc.badge.gearshape")
                    .foregroundStyle(Theme.accent)
                Text(profile.name)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                Spacer()
                StatusPill(
                    text: status.title,
                    color: lifecycleStatusColor(status.title, usable: status.isUsable))
                Menu {
                    Button("Remove profile", systemImage: "trash", role: .destructive) {
                        pendingProfileRemoval = profile.uuid
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .accessibilityLabel("Profile actions")
            }
            HStack(spacing: 6) {
                StatusPill(text: platformText(profile), color: Theme.accentSoft)
                Text(profile.applicationIdentifier ?? "unknown app")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                // A wildcard profile signs any bundle in the team, which is the
                // difference between "works for this app" and "works for any".
                if profile.applicationIdentifier?.hasSuffix("*") == true {
                    tagPill("Wildcard")
                }
                if let team = profile.teamIdentifiers.first {
                    tagPill(team)
                }
                if profile.provisionsAllDevices {
                    tagPill("All devices")
                }
            }
            HStack(spacing: 6) {
                Image(systemName: profile.signatureVerified ? "checkmark.seal.fill" : "exclamationmark.shield.fill")
                    .foregroundStyle(profile.signatureVerified ? Theme.success : Theme.warning)
                Text(profile.signatureVerified ? "CMS signature verified" : "Unverified; cannot authorize signing")
                    .font(.caption)
                    .foregroundStyle(profile.signatureVerified ? Theme.success : Theme.warning)
            }
            LabeledContent("Lifecycle status", value: status.title)
                .font(.caption)
            LabeledContent("Date validity", value: profileDateValidity(profile))
                .font(.caption)
            LabeledContent(
                "Team",
                value: profile.teamName.map { "\($0) · \(profile.teamIdentifiers.joined(separator: ", "))" }
                    ?? profile.teamIdentifiers.joined(separator: ", ")
            )
            .font(.caption)
            LabeledContent("Distribution", value: CertificateProfileLifecycle.distributionType(of: profile))
                .font(.caption)
            LabeledContent("Device scope", value: CertificateProfileLifecycle.deviceScope(of: profile))
                .font(.caption)
            Text(
                "Expires \(profile.expirationDate.formatted(date: .abbreviated, time: .shortened)) · \(expiryRemainingLabel(profile.expirationDate)) · \(CertificateProfileLifecycle.expiryForecast(expiration: profile.expirationDate).title)"
            )
            .font(.caption)
            .foregroundStyle(status.isUsable ? Theme.warning : Theme.danger)
            LabeledContent(
                "Stored certificate links",
                value: "\(exactIdentityMatches.count) exact · \(authorizedIdentities.count) currently authorized"
            )
            .font(.caption)
            if profile.signatureVerified {
                if authorizedIdentities.isEmpty {
                    Label(
                        profile.developerCertificates.isEmpty
                            ? "No authorized developer certificates are present in this verified profile."
                            : exactIdentityMatches.isEmpty
                                ? "No imported private-key identity fingerprint is listed in this profile's authorization data."
                                : "An exact certificate fingerprint is present, but team, validity, key availability, or fresh verified OCSP checks prevent a current relationship.",
                        systemImage: "person.crop.circle.badge.xmark"
                    )
                    .font(.caption)
                    .foregroundStyle(Theme.warning)
                } else {
                    Label(
                        "Verified certificate/team match: " + authorizedIdentities.map(\.label).sorted().joined(separator: ", "),
                        systemImage: "link"
                    )
                    .font(.caption)
                    .foregroundStyle(Theme.success)
                }
            } else {
                Label("Unverified payload metadata is inspection-only and never authorizes signing.", systemImage: "exclamationmark.shield")
                    .font(.caption)
                    .foregroundStyle(Theme.warning)
            }
            Text(profileCompatibilityMessage(profile))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            DisclosureGroup("Profile inspection") {
                LabeledContent("UUID", value: profile.uuid)
                    .textSelection(.enabled)
                LabeledContent("Created", value: profile.creationDate?.formatted(date: .abbreviated, time: .shortened) ?? "Not present")
                LabeledContent("Expires", value: profile.expirationDate.formatted(date: .abbreviated, time: .shortened))
                LabeledContent("Team IDs", value: profile.teamIdentifiers.joined(separator: ", "))
                LabeledContent("App ID prefixes", value: profile.applicationIdentifierPrefixes.joined(separator: ", "))
                LabeledContent("Provisioned devices", value: profile.provisionedDevices.map { "\($0.count)" } ?? "All eligible devices")
                LabeledContent("Authorized certificates", value: "\(profile.developerCertificates.count)")
                Text("Entitlement keys")
                    .font(.caption.weight(.medium))
                ForEach(profile.entitlements.keys.sorted(), id: \.self) { key in
                    Text(key)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                }
                Text("Raw profile contents and certificate private keys are not included.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .font(.caption)
        }
        .cardStyle()
    }

    /// Explains the checks relevant to choosing this profile. This is a
    /// certificate/team comparison only; bundle and device coverage are
    /// still checked by the signing preflight for each requested install.
    private func profileCompatibilityMessage(_ profile: ProvisioningProfile) -> String {
        guard profile.signatureVerified else {
            return "The profile can be inspected, but its CMS signature and trust chain are not verified."
        }
        let now = Date()
        if let creationDate = profile.creationDate, creationDate > profile.expirationDate {
            return "The profile creation date is after its expiration date. Re-import a valid profile."
        }
        guard profile.expirationDate > now else {
            return "This profile has expired and cannot authorize signing."
        }
        if let creationDate = profile.creationDate, creationDate > now {
            return "This profile is not valid until \(creationDate.formatted(date: .abbreviated, time: .shortened))."
        }
        guard
            let identity = signingStore.identities.first(where: { identity in
                profile.developerCertificates.contains(identity.certificateDER)
                    && identity.teamIdentifier.map { profile.matches(teamIdentifier: $0) } == true
            })
        else {
            return
                "No imported certificate matches this profile's exact developer-certificate membership and Team ID. Import a compatible identity or profile."
        }
        guard identity.isValid() else {
            return
                "Profile ‘\(profile.name)’ names \(identity.label), but that certificate is expired, not yet valid, or has incomplete validity dates. Replace the certificate before signing."
        }
        switch identity.signingKeyStatus {
        case .unavailable:
            return
                "Certificate \(identity.label) has no available private signing key. Re-import the PKCS#12 identity with its private key."
        case .unsupported:
            return
                "Certificate \(identity.label) has a key type the active signing backend cannot use. Choose a supported RSA or ECDSA identity."
        case .available:
            break
        }
        if profile.provisionsAllDevices {
            return
                "Verified profile and signing identity \(identity.label) match. This profile is not device-limited; fresh verified OCSP, exact app/extension assignment, and strict signing authorization are still checked when you sign."
        }
        if let deviceUDID = InstallTargetResolver.deviceUDID(environment: environment) {
            guard profile.isEligible(forDeviceUDID: deviceUDID) else {
                return
                    "Profile ‘\(profile.name)’ does not include the selected device (UDID ending \(deviceUDID.suffix(6))). Register it with the team and refresh the profile."
            }
            return
                "Verified profile and signing identity \(identity.label) match the selected device. Fresh verified OCSP and every app/extension assignment are rechecked by the strict signing path."
        }
        return
            "Certificate and team match \(identity.label), but this device-scoped profile has no target UDID to evaluate. Select a device or import an authenticated all-device profile. Fresh OCSP and exact app/extension authorization still run at signing time."
    }

    private func profileDateValidity(_ profile: ProvisioningProfile, now: Date = Date()) -> String {
        if let creationDate = profile.creationDate, creationDate > profile.expirationDate {
            return "Invalid: creation date is after expiration"
        }
        if let creationDate = profile.creationDate, creationDate > now {
            return "Not valid until \(creationDate.formatted(date: .abbreviated, time: .shortened))"
        }
        if profile.expirationDate <= now { return "Expired" }
        let forecast = CertificateProfileLifecycle.expiryForecast(
            expiration: profile.expirationDate, now: now
        ).title.lowercased()
        return "Current · \(expiryRemainingLabel(profile.expirationDate, now: now)) · \(forecast)"
    }

    private func expiryRemainingLabel(_ expiration: Date, now: Date = Date()) -> String {
        guard expiration > now else { return "expired" }
        let days = CertificateProfileLifecycle.remainingWholeDays(until: expiration, now: now)
        return days == 0 ? "less than 1 day remains" : "\(days) complete days remain"
    }

    /// The platforms a profile declares, defaulting to the one platform
    /// this store signs for.
    private func platformText(_ profile: ProvisioningProfile) -> String {
        ((profile.entitlements["platforms"] as? [String]) ?? ["iOS"])
            .joined(separator: ", ")
    }
}

/// Asks for a .p12 password.
private struct PasswordPromptSheet: View {
    let onSubmit: (String) -> Bool

    @State private var password: String
    @Environment(\.dismiss) private var dismiss

    init(initialPassword: String = "", onSubmit: @escaping (String) -> Bool) {
        self.onSubmit = onSubmit
        _password = State(initialValue: initialPassword)
    }
    var body: some View {
        NavigationStack {
            Form {
                SecureField("Password", text: $password)
                Text("The password you set when exporting the certificate.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .navigationTitle("Certificate password")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Import") {
                        if onSubmit(password) { dismiss() }
                    }
                    .disabled(password.isEmpty)
                }
            }
        }
        .presentationDetents([.height(220)])
    }
}

/// Requires an explicit new password before an identity is exported. The
/// original password is never shown or written to logs.
private struct PKCS12ExportPasswordSheet: View {
    let onSubmit: (String) -> Void

    @State private var password = ""
    @State private var confirmation = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                SecureField("New export password", text: $password)
                    .textContentType(.newPassword)
                SecureField("Confirm password", text: $confirmation)
                    .textContentType(.newPassword)
                Text("The exported .p12 will be re-encrypted with this password.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .navigationTitle("Protect certificate export")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Export") {
                        onSubmit(password)
                        dismiss()
                    }
                    .disabled(password.isEmpty || password != confirmation)
                }
            }
        }
        .presentationDetents([.height(280)])
    }
}
