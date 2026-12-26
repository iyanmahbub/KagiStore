//
//  CertificatesView.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
import CryptoKit
import KagiStoreKit
import UniformTypeIdentifiers

/// Certificates: identities, profiles, and account sign-in.
struct CertificatesView: View {
    @EnvironmentObject private var signingStore: SigningStore
    @EnvironmentObject private var settingsStore: SettingsStore
    @EnvironmentObject private var environment: AppEnvironment

    @State private var showSignIn = false
    @State private var showImportSheet = false
    @State private var importSheetStartsWithZIP = false
    @State private var pendingP12: URL?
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
            .sheet(isPresented: $showImportSheet) {
                ImportCertificateSheet(startsWithZIPImport: importSheetStartsWithZIP)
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
                    set: { if !$0 { pendingP12 = nil } }
                )
            ) {
                PasswordPromptSheet { password in
                    if let url = pendingP12 {
                        signingStore.importP12(contentsOf: url, password: password)
                    }
                    pendingP12 = nil
                }
            }
            .sheet(isPresented: $showSignIn) {
                AppleIDSignInSheet()
            }
            .onChange(of: environment.pendingP12URL) { _, staged in
                guard let staged else { return }
                pendingP12 = staged
                environment.pendingP12URL = nil
            }
            .alert(
                "Import",
                isPresented: Binding(
                    get: { signingStore.lastError != nil && pendingP12 == nil && !showSignIn },
                    set: { if !$0 { signingStore.lastError = nil } }
                )
            ) {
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
    }

    @ViewBuilder
    private var content: some View {
        if signingStore.identities.isEmpty && signingStore.profiles.isEmpty {
            EmptyStateView(
                icon: "lock.shield",
                title: "No certificates yet",
                message:
                    "Import a .p12 certificate and its provisioning profile, or sign in with an Apple ID to let KagiStore obtain them for you."
            )
        } else {
            ScrollView {
                LazyVStack(spacing: 14) {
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
                    lifecycleOverview
                    accountSection
                    identitiesSection
                    profilesSection
                }
                .padding()
            }
        }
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
            Text("Expiry forecasts use parsed dates from the currently imported certificate and profile records. Verified revocation is shown only when a fresh, fingerprint-bound OCSP result exists; no result does not mean ‘not revoked.’")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text("Expiry affects future signing readiness; it does not by itself stop an app already installed. Library records and saved preferences do not retain profile UUID-to-package assignments, so no package or saved-profile impact is inferred from display names or old expiry dates. Profile revocation is not inferred without trusted evidence.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text("The dashboard never substitutes the main app profile for an extension. Assign each nested bundle explicitly in Signing Studio; the production signing checks still decide authorization.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text("Apple account sessions remain separate from imported certificates. Certificates are identified by SHA-256 fingerprint, not the currently selected account.")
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
            let matchesTeam = teamQuery.isEmpty
                || (identity.teamIdentifier ?? "").localizedCaseInsensitiveContains(teamQuery)
            let forecast = identity.notAfter.map {
                CertificateProfileLifecycle.expiryForecast(expiration: $0, now: now)
            } ?? .beyond90Days
            return matchesTeam && passesFilter(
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
            return matchesTeam && passesFilter(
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
                    LabeledContent(
                        "Certificate/private-key association",
                        value: identity.certificateKeyMatchVerified
                            ? "Cryptographically matched" : "Not verified")
                        .font(.caption)
                    LabeledContent("Signing key", value: signingKeyDescription(identity.signingKeyStatus))
                        .font(.caption)
                    if let notAfter = identity.notAfter {
                        Text("Expires \(notAfter.formatted(date: .abbreviated, time: .shortened)) · \(expiryRemainingLabel(notAfter)) · \(CertificateProfileLifecycle.expiryForecast(expiration: notAfter).title)")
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
                            Label("Exact-fingerprint saved signing preferences: \(preferenceBundles.count)", systemImage: "arrow.trianglehead.2.clockwise.rotate.90")
                                .font(.caption.weight(.medium))
                            Text(preferenceBundles.prefix(4).joined(separator: ", ")
                                + (preferenceBundles.count > 4 ? ", …" : ""))
                                .font(.caption2).foregroundStyle(.secondary)
                                .textSelection(.enabled)
                            Text("These are preference references, not proof that a saved package currently uses this identity. Signing eligibility is recomputed when signing starts.")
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
                                        ? "xmark.octagon.fill" : "exclamationmark.triangle.fill")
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
            LabeledContent("Team", value: profile.teamName.map { "\($0) · \(profile.teamIdentifiers.joined(separator: ", "))" } ?? profile.teamIdentifiers.joined(separator: ", "))
                .font(.caption)
            LabeledContent("Distribution", value: CertificateProfileLifecycle.distributionType(of: profile))
                .font(.caption)
            LabeledContent("Device scope", value: CertificateProfileLifecycle.deviceScope(of: profile))
                .font(.caption)
            Text("Expires \(profile.expirationDate.formatted(date: .abbreviated, time: .shortened)) · \(expiryRemainingLabel(profile.expirationDate)) · \(CertificateProfileLifecycle.expiryForecast(expiration: profile.expirationDate).title)")
                .font(.caption)
                .foregroundStyle(status.isUsable ? Theme.warning : Theme.danger)
            if profile.signatureVerified {
                if authorizedIdentities.isEmpty {
                    Label(
                        profile.developerCertificates.isEmpty
                            ? "No authorized developer certificates are present in this verified profile."
                            : exactIdentityMatches.isEmpty
                                ? "No imported private-key identity fingerprint is listed in this profile's authorization data."
                                : "An exact certificate fingerprint is present, but team, validity, key availability, or fresh verified OCSP checks prevent a current relationship.",
                        systemImage: "person.crop.circle.badge.xmark")
                        .font(.caption)
                        .foregroundStyle(Theme.warning)
                } else {
                    Label(
                        "Verified certificate/team match: " + authorizedIdentities.map(\.label).sorted().joined(separator: ", "),
                        systemImage: "link")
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
        guard let identity = signingStore.identities.first(where: { identity in
            profile.developerCertificates.contains(identity.certificateDER)
                && identity.teamIdentifier.map { profile.matches(teamIdentifier: $0) } == true
        }) else {
            return "No imported certificate matches this profile's exact developer-certificate membership and Team ID. Import a compatible identity or profile."
        }
        guard identity.isValid() else {
            return "Profile ‘\(profile.name)’ names \(identity.label), but that certificate is expired, not yet valid, or has incomplete validity dates. Replace the certificate before signing."
        }
        switch identity.signingKeyStatus {
        case .unavailable:
            return "Certificate \(identity.label) has no available private signing key. Re-import the PKCS#12 identity with its private key."
        case .unsupported:
            return "Certificate \(identity.label) has a key type the active signing backend cannot use. Choose a supported RSA or ECDSA identity."
        case .available:
            break
        }
        if profile.provisionsAllDevices {
            return "Verified profile and signing identity \(identity.label) match. This profile is not device-limited; fresh verified OCSP, exact app/extension assignment, and strict signing authorization are still checked when you sign."
        }
        if let deviceUDID = InstallTargetResolver.deviceUDID(environment: environment) {
            guard profile.isEligible(forDeviceUDID: deviceUDID) else {
                return "Profile ‘\(profile.name)’ does not include the selected device (UDID ending \(deviceUDID.suffix(6))). Register it with the team and refresh the profile."
            }
            return "Verified profile and signing identity \(identity.label) match the selected device. Fresh verified OCSP and every app/extension assignment are rechecked by the strict signing path."
        }
        return "Certificate and team match \(identity.label), but this device-scoped profile has no target UDID to evaluate. Select a device or import an authenticated all-device profile. Fresh OCSP and exact app/extension authorization still run at signing time."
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
            expiration: profile.expirationDate, now: now).title.lowercased()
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
    let onSubmit: (String) -> Void

    @State private var password = ""
    @Environment(\.dismiss) private var dismiss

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
                        onSubmit(password)
                        dismiss()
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
