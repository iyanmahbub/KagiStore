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
                Text(signingStore.lastError ?? "")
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
                    accountSection
                    identitiesSection
                    profilesSection
                }
                .padding()
            }
        }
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
            if signingStore.identities.isEmpty {
                Text("None imported")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .cardStyle()
            }
            ForEach(signingStore.identities, id: \.certificateDER) { identity in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Image(systemName: identity.isValid() ? "checkmark.shield" : "xmark.shield")
                            .foregroundStyle(identity.isValid() ? Theme.success : Theme.danger)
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
                        ExpiryPill(expiry: identity.notAfter)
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
                        revocationRow(status)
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

    private func identityValidityMessage(_ identity: PKCS12Identity) -> String {
        let now = Date()
        if let notAfter = identity.notAfter, notAfter <= now {
            return "Certificate expired; signing is unavailable."
        }
        if let notBefore = identity.notBefore, notBefore > now {
            return "Certificate is not valid until \(notBefore.formatted(date: .abbreviated, time: .shortened))."
        }
        return "Certificate validity dates are missing or invalid; signing is unavailable."
    }

    @ViewBuilder
    private func revocationRow(_ status: RevocationStatus) -> some View {
        switch status.state {
        case .valid:
            Label("OCSP: good", systemImage: "checkmark.seal")
                .font(.caption)
                .foregroundStyle(Theme.success)
        case .revoked:
            VStack(alignment: .leading, spacing: 2) {
                Label("OCSP: revoked", systemImage: "xmark.octagon.fill")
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
            if signingStore.profiles.isEmpty {
                Text("None imported")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .cardStyle()
            }
            ForEach(signingStore.profiles.map(ProfileRow.init)) { row in
                profileCard(row.profile)
            }
        }
    }

    /// Identifiable view of a profile so the row list needs no key path.
    private struct ProfileRow: Identifiable {
        let profile: ProvisioningProfile
        var id: String { profile.uuid }
    }

    private func profileCard(_ profile: ProvisioningProfile) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(systemName: "doc.badge.gearshape")
                    .foregroundStyle(Theme.accent)
                Text(profile.name)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                Spacer()
                if profile.signatureVerified {
                    ExpiryPill(expiry: profile.expirationDate)
                } else {
                    StatusPill(text: "Untrusted payload", color: Theme.warning)
                }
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
            Text(profileCompatibilityMessage(profile))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            DisclosureGroup("Profile inspection") {
                LabeledContent("UUID", value: profile.uuid)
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
            return "Verified profile and signing identity \(identity.label) match. This profile is not device-limited; exact app and extension App ID compatibility is checked in Signing Studio."
        }
        if let deviceUDID = UserDefaults.standard.string(forKey: "deviceUDID"), !deviceUDID.isEmpty {
            guard profile.isEligible(forDeviceUDID: deviceUDID) else {
                return "Profile ‘\(profile.name)’ does not include the selected device (UDID ending \(deviceUDID.suffix(6))). Register it with the team and refresh the profile."
            }
            return "Verified profile and signing identity \(identity.label) match the selected device. Exact app and extension App ID compatibility is checked in Signing Studio."
        }
        return "Certificate and team match \(identity.label), but the profile is device-scoped and no target UDID is available. Select a device or import an authenticated all-device profile. Exact app/extension compatibility is checked in Signing Studio."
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
