// Copyright (c) KagiStore. All rights reserved.

import CoreDomain
import CoreInfrastructure
import Foundation
import LocalAuthentication
import SigningEngine
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

/// Entry namespace for the Certificates feature.
public enum CertificatesFeature {}

/// Keychain storage keys for imported certificate material.
enum CertificateVaultKeys {
    static func p12(_ id: UUID) -> String { "certificate.p12.\(id.uuidString)" }
    static func password(_ id: UUID) -> String { "certificate.password.\(id.uuidString)" }
    static func provision(_ id: UUID) -> String { "certificate.provision.\(id.uuidString)" }
    static func appleIDCredentials(_ id: UUID) -> String { "appleid.credentials.\(id.uuidString)" }
    static func anisetteRecord(_ host: String) -> String { "anisette.record.\(host)" }
}

/// Primary Certificates dashboard showing imported `.p12` + `.mobileprovision` identities, Free Apple ID accounts, and live OCSP health.
struct CertificatesView: View {
    let container: AppContainer
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \StoredCertificate.importedAt, order: .reverse) private var certificates: [StoredCertificate]
    @Query(sort: \StoredAppleIDAccount.updatedAt, order: .reverse) private var appleIDAccounts: [StoredAppleIDAccount]
    @AppStorage("deviceUDID") private var deviceUDID = ""
    @State private var showingImportSheet = false
    @State private var showingAppleIDSheet = false
    @State private var isCheckingAll = false
    @State private var alertMessage: String?

    var body: some View {
        List {
            deviceUDIDSection

            if !appleIDAccounts.isEmpty {
                Section("Free Apple ID Accounts") {
                    ForEach(appleIDAccounts) { account in
                        AppleIDAccountRow(account: account)
                            .swipeActions(edge: .trailing) {
                                Button(role: .destructive) {
                                    deleteAppleIDAccount(account)
                                } label: {
                                    Label("Remove", systemImage: "trash")
                                }
                            }
                    }
                }
            }

            Section {
                if certificates.isEmpty {
                    StatusCardView(
                        title: "No signing certificates",
                        detail: "Import a .p12 certificate and .mobileprovision profile or sign in with a Free Apple ID."
                    )
                } else {
                    ForEach(certificates) { cert in
                        NavigationLink {
                            CertificateDetailView(certificate: cert, container: container)
                        } label: {
                            CertificateRowView(certificate: cert, deviceUDID: deviceUDID)
                        }
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) {
                                deleteCertificate(cert)
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                    }
                }
            } header: {
                HStack {
                    Text("Developer & Enterprise Certificates")
                    Spacer()
                    if !certificates.isEmpty {
                        Button {
                            Task { await checkAllCertificates() }
                        } label: {
                            if isCheckingAll {
                                ProgressView().controlSize(.small)
                            } else {
                                Text("Check All OCSP").font(.caption.weight(.semibold))
                            }
                        }
                        .disabled(isCheckingAll)
                    }
                }
            }
        }
        .navigationTitle("Certificates")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button {
                        showingImportSheet = true
                    } label: {
                        Label("Import .p12 + Profile", systemImage: "signature")
                    }
                    Button {
                        showingAppleIDSheet = true
                    } label: {
                        Label("Sign in with Free Apple ID", systemImage: "person.badge.key.fill")
                    }
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("Add signing identity")
            }
        }
        .sheet(isPresented: $showingImportSheet) {
            ImportCertificateSheet(container: container)
        }
        .sheet(isPresented: $showingAppleIDSheet) {
            AppleIDSignInSheet(container: container)
        }
        .alert("Certificate Check", isPresented: Binding(
            get: { alertMessage != nil },
            set: { if !$0 { alertMessage = nil } }
        )) {
            Button("OK", role: .cancel) { alertMessage = nil }
        } message: {
            Text(alertMessage ?? "")
        }
    }

    private var deviceUDIDSection: some View {
        Section {
            HStack {
                Image(systemName: "iphone.gen3")
                    .foregroundStyle(.tint)
                TextField("Current Device UDID (for provisioning match)", text: $deviceUDID)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .font(.subheadline.monospaced())
            }
        } header: {
            Text("Device Provisioning")
        } footer: {
            Text("Used to verify ProvisionedDevices inclusion before signing and register devices with Free Apple IDs.")
        }
    }

    @MainActor
    private func checkAllCertificates() async {
        guard !isCheckingAll else { return }
        isCheckingAll = true
        defer { isCheckingAll = false }

        for cert in certificates {
            let certID = cert.id
            guard let p12Data = try? await container.vault.data(for: CertificateVaultKeys.p12(certID)),
                  let passData = try? await container.vault.data(for: CertificateVaultKeys.password(certID)) else {
                continue
            }
            let password = String(data: passData, encoding: .utf8) ?? ""
            let provData = try? await container.vault.data(for: CertificateVaultKeys.provision(certID))
            let status = await container.ocspChecker.checkPKCS12(
                data: p12Data,
                password: password,
                mobileProvisionData: provData
            )
            cert.applyRevocationStatus(status)
        }
        try? modelContext.save()
        container.refreshCertificateHealthWidget()
    }

    @MainActor
    private func deleteCertificate(_ cert: StoredCertificate) {
        let certID = cert.id
        modelContext.delete(cert)
        try? modelContext.save()
        container.refreshCertificateHealthWidget()
        Task {
            try? await container.vault.delete(CertificateVaultKeys.p12(certID))
            try? await container.vault.delete(CertificateVaultKeys.password(certID))
            try? await container.vault.delete(CertificateVaultKeys.provision(certID))
        }
    }

    @MainActor
    private func deleteAppleIDAccount(_ account: StoredAppleIDAccount) {
        let accountID = account.id
        modelContext.delete(account)
        try? modelContext.save()
        Task {
            try? await container.vault.delete(CertificateVaultKeys.appleIDCredentials(accountID))
        }
    }
}

private struct CertificateRowView: View {
    let certificate: StoredCertificate
    let deviceUDID: String

    private var daysRemaining: Int? {
        guard let expiry = certificate.expirationDate else { return nil }
        return Calendar.current.dateComponents([.day], from: .now, to: expiry).day
    }

    private var udidMatched: Bool? {
        if certificate.provisionsAllDevices { return true }
        guard let normalized = UDIDMatcher.normalizeUDID(deviceUDID) else { return nil }
        return certificate.provisionedDevices.contains { UDIDMatcher.normalizeUDID($0) == normalized }
    }

    var body: some View {
        HStack(spacing: 14) {
            ExpiryCountdownRing(expirationDate: certificate.expirationDate, size: 44)
            VStack(alignment: .leading, spacing: 4) {
                Text(certificate.name)
                    .font(.headline)
                    .lineLimit(1)
                Text(certificate.teamName ?? certificate.teamIdentifier ?? "Developer Team")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    OCSPBadgePill(status: certificate.revocationStatus)
                    if let udidMatched {
                        Label(
                            udidMatched ? "UDID Included" : "UDID Missing",
                            systemImage: udidMatched ? "checkmark.shield.fill" : "exclamationmark.triangle.fill"
                        )
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(udidMatched ? .green : .orange)
                    }
                }
            }
            Spacer()
            if let daysRemaining {
                Text(daysRemaining >= 0 ? "\(daysRemaining)d" : "Expired")
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .foregroundStyle(daysRemaining > 7 ? Color.secondary : Color.red)
            }
        }
        .padding(.vertical, 4)
    }
}

private struct AppleIDAccountRow: View {
    let account: StoredAppleIDAccount

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label(account.appleIDEmail, systemImage: "person.crop.circle.badge.checkmark")
                    .font(.headline)
                Spacer()
                Text("7-Day Dev")
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(.blue.opacity(0.14), in: Capsule())
                    .foregroundStyle(.blue)
            }
            HStack(spacing: 12) {
                Text("Team: \(account.teamIdentifier)")
                Text("App IDs: \(account.registeredAppIDCount)/\(account.maxWeeklyAppIDs)")
                Text("Renews \(account.expirationDate, style: .relative)")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
    }
}

/// Visual circular progress ring representing remaining certificate validity.
struct ExpiryCountdownRing: View {
    let expirationDate: Date?
    var size: CGFloat = 56

    private var progress: Double {
        guard let expirationDate else { return 0.5 }
        let remaining = expirationDate.timeIntervalSinceNow
        if remaining <= 0 { return 0 }
        let yearSeconds: Double = 365 * 86_400
        return min(1.0, max(0.04, remaining / yearSeconds))
    }

    private var tintColor: Color {
        guard let expirationDate else { return .secondary }
        let days = expirationDate.timeIntervalSinceNow / 86_400
        if days <= 0 { return .red }
        if days <= 7 { return .orange }
        return .green
    }

    var body: some View {
        ZStack {
            Circle()
                .stroke(tintColor.opacity(0.18), lineWidth: 5)
            Circle()
                .trim(from: 0, to: progress)
                .stroke(tintColor, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Image(systemName: progress > 0 ? "checkmark.seal.fill" : "xmark.seal.fill")
                .font(.system(size: size * 0.36))
                .foregroundStyle(tintColor)
        }
        .frame(width: size, height: size)
    }
}

/// Compact pill displaying live Apple OCSP revocation status.
struct OCSPBadgePill: View {
    let status: RevocationStatus

    private var color: Color {
        switch status {
        case .valid: .green
        case .revoked: .red
        case .unknown: .secondary
        case .checkFailed: .orange
        }
    }

    var body: some View {
        Text(status.displayTitle)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background(color.opacity(0.15), in: Capsule())
            .foregroundStyle(color)
    }
}

/// Import sheet for `.p12` certificate + password + `.mobileprovision` profile.
struct ImportCertificateSheet: View {
    let container: AppContainer
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @AppStorage("deviceUDID") private var deviceUDID = ""

    @State private var nickname = ""
    @State private var password = ""
    @State private var p12URL: URL?
    @State private var provisionURL: URL?
    @State private var pendingTempCopyURL: URL?
    @State private var pickingTarget: PickerTarget?
    @State private var isImporting = false
    @State private var errorMessage: String?

    private enum PickerTarget: Identifiable {
        case p12
        case provision
        var id: String { self == .p12 ? "p12" : "provision" }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Identity Files") {
                    Button {
                        pickingTarget = .p12
                    } label: {
                        HStack {
                            Label("Certificate (.p12)", systemImage: "key.fill")
                            Spacer()
                            Text(p12URL?.lastPathComponent ?? "Choose File")
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }

                    SecureField("PKCS#12 Password", text: $password)
                        .textContentType(.password)

                    Button {
                        pickingTarget = .provision
                    } label: {
                        HStack {
                            Label("Provisioning Profile", systemImage: "doc.badge.gearshape.fill")
                            Spacer()
                            Text(provisionURL?.lastPathComponent ?? "Choose File")
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                }

                Section("Display") {
                    TextField("Optional Nickname", text: $nickname)
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .foregroundStyle(.red)
                            .font(.footnote)
                    }
                }
            }
            .navigationTitle("Import Certificate")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        Task { await performImport() }
                    } label: {
                        if isImporting { ProgressView() } else { Text("Import") }
                    }
                    .disabled(p12URL == nil || provisionURL == nil || isImporting)
                }
            }
            .fileImporter(
                isPresented: Binding(
                    get: { pickingTarget != nil },
                    set: { if !$0 { pickingTarget = nil } }
                ),
                allowedContentTypes: allowedTypes(for: pickingTarget),
                allowsMultipleSelection: false
            ) { result in
                handlePickedFile(result)
            }
            .onDisappear {
                cleanupTemporaryFiles()
            }
        }
    }

    private func allowedTypes(for target: PickerTarget?) -> [UTType] {
        switch target {
        case .p12:
            return [UTType.pkcs12, UTType.data]
        case .provision:
            let mobileProv = UTType(filenameExtension: "mobileprovision") ?? .data
            return [mobileProv, .data]
        case nil:
            return [.data]
        }
    }

    private func handlePickedFile(_ result: Result<[URL], any Error>) {
        let currentTarget = pickingTarget
        pickingTarget = nil
        guard let currentTarget, case .success(let urls) = result, let selected = urls.first else { return }

        let tempCopy = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(UUID().uuidString)-\(selected.lastPathComponent)")
        pendingTempCopyURL = tempCopy
        Task {
            let scoped = selected.startAccessingSecurityScopedResource()
            defer { if scoped { selected.stopAccessingSecurityScopedResource() } }
            do {
                let maximumSize = AppContainer.maximumIncomingCredentialFileSize
                try await Task.detached(priority: .userInitiated) {
                    let data = try BoundedFileReader.read(from: selected, maximumSize: maximumSize)
                    try data.write(to: tempCopy, options: [.atomic, .completeFileProtection])
                }.value
                guard pendingTempCopyURL == tempCopy else {
                    try? FileManager.default.removeItem(at: tempCopy)
                    return
                }
                pendingTempCopyURL = nil
                let previousURL: URL?
                if currentTarget == .p12 {
                    previousURL = p12URL
                    p12URL = tempCopy
                } else {
                    previousURL = provisionURL
                    provisionURL = tempCopy
                }
                if let previousURL { try? FileManager.default.removeItem(at: previousURL) }
                errorMessage = nil
            } catch BoundedFileReader.ReadError.emptyFile {
                try? FileManager.default.removeItem(at: tempCopy)
                if pendingTempCopyURL == tempCopy { pendingTempCopyURL = nil }
                errorMessage = "The selected certificate or profile file is empty."
            } catch BoundedFileReader.ReadError.exceedsMaximumSize {
                try? FileManager.default.removeItem(at: tempCopy)
                if pendingTempCopyURL == tempCopy { pendingTempCopyURL = nil }
                errorMessage = "Certificate and profile files must be no larger than 32 MiB."
            } catch {
                try? FileManager.default.removeItem(at: tempCopy)
                if pendingTempCopyURL == tempCopy { pendingTempCopyURL = nil }
                errorMessage = error.localizedDescription
            }
        }
    }

    private func cleanupTemporaryFiles() {
        if let pendingTempCopyURL { try? FileManager.default.removeItem(at: pendingTempCopyURL) }
        if let p12URL { try? FileManager.default.removeItem(at: p12URL) }
        if let provisionURL { try? FileManager.default.removeItem(at: provisionURL) }
        pendingTempCopyURL = nil
        p12URL = nil
        provisionURL = nil
    }

    @MainActor
    private func performImport() async {
        guard let p12URL, let provisionURL else { return }
        isImporting = true
        defer { isImporting = false }

        do {
            let maximumFileSize = AppContainer.maximumIncomingCredentialFileSize
            let (p12Data, provData) = try await Task.detached(priority: .userInitiated) {
                (
                    try BoundedFileReader.read(from: p12URL, maximumSize: maximumFileSize),
                    try BoundedFileReader.read(from: provisionURL, maximumSize: maximumFileSize)
                )
            }.value

            guard let extracted = OCSPRevocationChecker.extractCertificatesFromPKCS12(data: p12Data, password: password) else {
                errorMessage = "Could not unlock .p12 file. Check the password and try again."
                return
            }

            let certSummary = try OCSPRevocationChecker.parseCertificate(der: extracted.leaf)
            let provPlist = try MobileProvisionParser.propertyList(from: provData)
            let udidMatch = container.udidMatcher.evaluate(propertyList: provPlist, deviceUDID: deviceUDID)

            let entitlementsDict = (provPlist["Entitlements"] as? [String: Any]) ?? [:]
            let entitlementsXMLData = try? PropertyListSerialization.data(fromPropertyList: entitlementsDict, format: .xml, options: 0)
            let entitlementsXML = entitlementsXMLData.flatMap { String(data: $0, encoding: .utf8) }

            let liveStatus = await container.ocspChecker.checkPKCS12(
                data: p12Data,
                password: password,
                mobileProvisionData: provData
            )

            let effectiveExpiration: Date?
            if let certExp = certSummary.notAfter, let profExp = udidMatch.expirationDate {
                effectiveExpiration = min(certExp, profExp)
            } else {
                effectiveExpiration = certSummary.notAfter ?? udidMatch.expirationDate
            }

            let resolvedName = nickname.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? certSummary.commonName
                : nickname.trimmingCharacters(in: .whitespacesAndNewlines)

            let stored = StoredCertificate(
                name: resolvedName,
                expirationDate: effectiveExpiration,
                teamName: udidMatch.teamName ?? certSummary.organization,
                teamIdentifier: udidMatch.teamIdentifier ?? certSummary.organizationalUnit,
                serialNumberHex: certSummary.serialNumberHex,
                distributionKindRaw: udidMatch.distributionKind.rawValue,
                provisionsAllDevices: udidMatch.provisionsAllDevices,
                provisionedDevices: udidMatch.provisionedDevices,
                appGroups: udidMatch.appGroups,
                entitlementKeys: udidMatch.entitlementKeys,
                entitlementsXML: entitlementsXML
            )
            stored.applyRevocationStatus(liveStatus)

            try await container.vault.save(p12Data, for: CertificateVaultKeys.p12(stored.id))
            try await container.vault.save(Data(password.utf8), for: CertificateVaultKeys.password(stored.id))
            try await container.vault.save(provData, for: CertificateVaultKeys.provision(stored.id))

            modelContext.insert(stored)
            try modelContext.save()
            container.refreshCertificateHealthWidget()
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

/// Free Apple ID sign-in sheet with Anisette v3 server configuration and 2FA code prompt.
struct AppleIDSignInSheet: View {
    let container: AppContainer
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @AppStorage("deviceUDID") private var deviceUDID = ""

    @State private var email = ""
    @State private var password = ""
    @State private var anisetteURLString = ""
    @State private var isSigningIn = false
    @State private var errorMessage: String?
    @State private var awaiting2FA = false
    @State private var twoFactorSentViaSMS = false
    @State private var twoFactorCode = ""
    @State private var twoFactorContinuation: CheckedContinuation<String?, Never>?

    var body: some View {
        NavigationStack {
            Form {
                Section("Apple Developer Account") {
                    TextField("Apple ID Email", text: $email)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.emailAddress)
                        .autocorrectionDisabled()
                    SecureField("Password", text: $password)
                        .textContentType(.password)
                }

                Section {
                    TextField("Anisette v3 Server URL", text: $anisetteURLString)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                        .autocorrectionDisabled()
                    TextField("Device UDID", text: $deviceUDID)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                } header: {
                    Text("Provisioning & Anisette v3")
                } footer: {
                    Text("Generates Anisette v3 headers, creates a local 2048-bit RSA keypair + CSR, registers your device UDID, and issues 7-day development profiles.")
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .foregroundStyle(.red)
                            .font(.footnote)
                    }
                }
            }
            .navigationTitle("Free Apple ID")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        Task { await signIn() }
                    } label: {
                        if isSigningIn { ProgressView() } else { Text("Sign In") }
                    }
                    .disabled(email.isEmpty || password.isEmpty || isSigningIn)
                }
            }
            .onAppear {
                if anisetteURLString.isEmpty {
                    anisetteURLString = container.configuration.anisetteServerURL?.absoluteString
                        ?? AppleIDSigningService.defaultAnisetteURL.absoluteString
                }
            }
            .alert(
                twoFactorSentViaSMS ? "SMS Verification Code" : "Two-Factor Authentication",
                isPresented: $awaiting2FA
            ) {
                TextField("6-digit code", text: $twoFactorCode)
                    .keyboardType(.numberPad)
                Button("Verify") {
                    let submitted = twoFactorCode
                    twoFactorCode = ""
                    twoFactorContinuation?.resume(returning: submitted)
                    twoFactorContinuation = nil
                }
                Button("Cancel", role: .cancel) {
                    twoFactorCode = ""
                    twoFactorContinuation?.resume(returning: nil)
                    twoFactorContinuation = nil
                }
            } message: {
                Text("Enter the 6-digit verification code sent to your trusted device or phone number.")
            }
        }
    }

    @MainActor
    private func signIn() async {
        isSigningIn = true
        errorMessage = nil
        defer { isSigningIn = false }

        let resolvedAnisette = URL(string: anisetteURLString.trimmingCharacters(in: .whitespacesAndNewlines))
            ?? container.configuration.anisetteServerURL
            ?? AppleIDSigningService.defaultAnisetteURL
        let hostKey = resolvedAnisette.host ?? "default"

        let existingRecord: AnisetteProvisioningRecord?
        if let recordData = try? await container.vault.data(for: CertificateVaultKeys.anisetteRecord(hostKey)) {
            existingRecord = try? JSONDecoder().decode(AnisetteProvisioningRecord.self, from: recordData)
        } else {
            existingRecord = nil
        }

        do {
            let (credentials, updatedRecord) = try await container.appleIDSigner.authenticateAndPrepareIdentity(
                appleIDEmail: email,
                password: password,
                deviceUDID: deviceUDID,
                anisetteServerURL: resolvedAnisette,
                existingAnisetteRecord: existingRecord
            ) { sentViaSMS in
                await requestTwoFactorCode(sentViaSMS: sentViaSMS)
            }

            if let encodedRecord = try? JSONEncoder().encode(updatedRecord) {
                try? await container.vault.save(encodedRecord, for: CertificateVaultKeys.anisetteRecord(hostKey))
            }

            let summary = credentials.summary
            let storedAccount = StoredAppleIDAccount(
                id: summary.id,
                appleIDEmail: summary.appleIDEmail,
                teamIdentifier: summary.teamIdentifier,
                teamName: summary.teamName,
                certificateSerialNumber: summary.certificateSerialNumber,
                expirationDate: summary.expirationDate,
                registeredAppIDCount: summary.registeredAppIDCount,
                maxWeeklyAppIDs: summary.maxWeeklyAppIDs,
                anisetteServerURL: summary.anisetteServerURL
            )

            let encodedCreds = try JSONEncoder().encode(credentials)
            try await container.vault.save(encodedCreds, for: CertificateVaultKeys.appleIDCredentials(storedAccount.id))

            modelContext.insert(storedAccount)
            try modelContext.save()
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    @MainActor
    private func requestTwoFactorCode(sentViaSMS: Bool) async -> String? {
        twoFactorSentViaSMS = sentViaSMS
        twoFactorCode = ""
        awaiting2FA = true
        return await withCheckedContinuation { continuation in
            twoFactorContinuation = continuation
        }
    }
}

/// Detailed certificate inspector with expiry countdown rings, live OCSP "Check Now", UDID match indicator, capabilities/entitlements viewer, and Face ID-protected `.p12` export.
struct CertificateDetailView: View {
    @Bindable var certificate: StoredCertificate
    let container: AppContainer
    @Environment(\.modelContext) private var modelContext
    @AppStorage("deviceUDID") private var deviceUDID = ""

    @State private var isCheckingOCSP = false
    @State private var exportedP12Document: ExportedPKCS12Document?
    @State private var showingExportExporter = false
    @State private var statusAlertMessage: String?

    private var udidStatusDescription: (included: Bool, detail: String) {
        if certificate.provisionsAllDevices {
            return (true, "Enterprise profile provisions all iOS devices.")
        }
        guard let normalized = UDIDMatcher.normalizeUDID(deviceUDID) else {
            return (!certificate.provisionedDevices.isEmpty, "\(certificate.provisionedDevices.count) provisioned device(s). Enter your UDID to verify inclusion.")
        }
        let matched = certificate.provisionedDevices.contains { UDIDMatcher.normalizeUDID($0) == normalized }
        return (
            matched,
            matched
                ? "Device UDID \(normalized) is authorized by this profile."
                : "Device UDID \(normalized) is NOT listed in ProvisionedDevices (\(certificate.provisionedDevices.count) total)."
        )
    }

    var body: some View {
        List {
            Section {
                HStack(spacing: 18) {
                    ExpiryCountdownRing(expirationDate: certificate.expirationDate, size: 70)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(certificate.name)
                            .font(.title3.bold())
                        Text(certificate.teamName ?? "Apple Developer")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        if let exp = certificate.expirationDate {
                            Text("Expires \(exp.formatted(date: .abbreviated, time: .shortened))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(.vertical, 6)
            }

            Section("Live Apple OCSP Status") {
                HStack {
                    Label("Revocation State", systemImage: "network.badge.shield.half.filled")
                    Spacer()
                    OCSPBadgePill(status: certificate.revocationStatus)
                }
                if case .revoked(let date, let reason) = certificate.revocationStatus {
                    if let date {
                        LabeledContent("Revoked On", value: date.formatted(date: .abbreviated, time: .shortened))
                    }
                    if let reason {
                        LabeledContent("Reason", value: reason)
                    }
                }
                if let checked = certificate.lastOCSPCheckAt {
                    LabeledContent("Last Checked", value: checked.formatted(date: .abbreviated, time: .shortened))
                }
                Button {
                    Task { await checkOCSPNow() }
                } label: {
                    HStack {
                        Label("Check Now", systemImage: "arrow.triangle.2.circlepath")
                        Spacer()
                        if isCheckingOCSP { ProgressView() }
                    }
                }
                .disabled(isCheckingOCSP)
            }

            Section("UDID & Distribution") {
                LabeledContent("Distribution", value: certificate.distributionKindRaw.capitalized)
                if let teamID = certificate.teamIdentifier {
                    LabeledContent("Team ID", value: teamID)
                }
                if let serial = certificate.serialNumberHex {
                    LabeledContent("Serial", value: serial)
                }
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: udidStatusDescription.included ? "checkmark.shield.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(udidStatusDescription.included ? .green : .orange)
                    Text(udidStatusDescription.detail)
                        .font(.subheadline)
                }
            }

            Section("Capabilities & Entitlements (\(certificate.entitlementKeys.count))") {
                if !certificate.appGroups.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Authorized App Groups")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        ForEach(certificate.appGroups, id: \.self) { group in
                            Text(group)
                                .font(.caption.monospaced())
                        }
                    }
                }
                ForEach(certificate.entitlementKeys, id: \.self) { key in
                    Label(key, systemImage: "checkmark.circle")
                        .font(.caption.monospaced())
                }
                if let xml = certificate.entitlementsXML, !xml.isEmpty {
                    DisclosureGroup("Raw Entitlements XML") {
                        ScrollView(.horizontal, showsIndicators: true) {
                            Text(xml)
                                .font(.caption2.monospaced())
                                .textSelection(.enabled)
                        }
                    }
                }
            }

            Section("Security & Backup") {
                Button {
                    Task { await authenticateAndExportP12() }
                } label: {
                    Label("Export .p12 Certificate (Face ID)", systemImage: "faceid")
                }
            }
        }
        .navigationTitle("Certificate Details")
        .navigationBarTitleDisplayMode(.inline)
        .fileExporter(
            isPresented: $showingExportExporter,
            document: exportedP12Document,
            contentType: .pkcs12,
            defaultFilename: "\(certificate.name.replacingOccurrences(of: " ", with: "-")).p12"
        ) { result in
            if case .failure(let err) = result {
                statusAlertMessage = err.localizedDescription
            }
            exportedP12Document = nil
        }
        .alert("Certificate", isPresented: Binding(
            get: { statusAlertMessage != nil },
            set: { if !$0 { statusAlertMessage = nil } }
        )) {
            Button("OK", role: .cancel) { statusAlertMessage = nil }
        } message: {
            Text(statusAlertMessage ?? "")
        }
    }

    @MainActor
    private func checkOCSPNow() async {
        guard !isCheckingOCSP else { return }
        isCheckingOCSP = true
        defer { isCheckingOCSP = false }

        let certID = certificate.id
        guard let p12Data = try? await container.vault.data(for: CertificateVaultKeys.p12(certID)),
              let passData = try? await container.vault.data(for: CertificateVaultKeys.password(certID)) else {
            statusAlertMessage = "Certificate credentials are missing from the Keychain Vault."
            return
        }
        let password = String(data: passData, encoding: .utf8) ?? ""
        let provData = try? await container.vault.data(for: CertificateVaultKeys.provision(certID))
        let status = await container.ocspChecker.checkPKCS12(
            data: p12Data,
            password: password,
            mobileProvisionData: provData
        )
        certificate.applyRevocationStatus(status)
        try? modelContext.save()
        container.refreshCertificateHealthWidget()
    }

    @MainActor
    private func authenticateAndExportP12() async {
        let authContext = LAContext()
        var authError: NSError?
        let reason = "Authenticate to export the private signing certificate (.p12)."

        let authenticated: Bool
        if authContext.canEvaluatePolicy(.deviceOwnerAuthentication, error: &authError) {
            do {
                authenticated = try await authContext.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
            } catch {
                statusAlertMessage = error.localizedDescription
                return
            }
        } else {
            statusAlertMessage = authError?.localizedDescription ?? "Biometric or passcode authentication is required to export .p12 credentials."
            return
        }

        guard authenticated else { return }
        guard let p12Data = try? await container.vault.data(for: CertificateVaultKeys.p12(certificate.id)) else {
            statusAlertMessage = "Could not retrieve .p12 archive from Keychain Vault."
            return
        }
        exportedP12Document = ExportedPKCS12Document(data: p12Data)
        showingExportExporter = true
    }
}

struct ExportedPKCS12Document: FileDocument {
    static var readableContentTypes: [UTType] { [.pkcs12, .data] }
    var data: Data

    init(data: Data) {
        self.data = data
    }

    init(configuration: ReadConfiguration) throws {
        self.data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
