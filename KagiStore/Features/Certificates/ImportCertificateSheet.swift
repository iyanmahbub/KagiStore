//
//  ImportCertificateSheet.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
import UIKit
import KagiStoreKit

/// Import sheet for a `.p12` identity, its optional password, and a
/// `.mobileprovision` profile — or a ZIP bundle that contains all three.
struct ImportCertificateSheet: View {
    var startsWithZIPImport = false
    var initialArchiveURL: URL?
    var initialP12URL: URL?
    var initialPassword = ""

    @EnvironmentObject var signingStore: SigningStore
    @EnvironmentObject var environment: AppEnvironment
    @Environment(\.dismiss) var dismiss

    @AppStorage("deviceUDID") private var deviceUDID = ""

    @State var nickname = ""
    @State var password = ""
    @State var p12URL: URL?
    @State var provisionURL: URL?
    @State var pendingTempCopyURL: URL?
    @State var archiveExtractionDirectory: URL?
    @State private var didPresentInitialBundlePicker = false
    @State var pickingTarget: PickerTarget?
    @State var isPickerPresented = false
    @State var isImporting = false
    @State var errorMessage: String?
    @State private var revealsPassword = false
    @State var passwordValid: Bool?
    @State private var profileMatched: Bool?
    @State private var deviceIncluded: Bool?
    @State var validationGeneration = CertificateImportValidationGeneration()
    /// Prevents an older ZIP extraction from replacing a newer file selection.
    @State var zipImportGeneration: UInt64 = 0

    enum PickerTarget: Identifiable, Equatable {
        case p12
        case provision
        var id: String { self == .p12 ? "p12" : "provision" }
    }

    var body: some View {
        NavigationStack {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 16) {
                    importHeader
                    identityFilesCard
                    identityDetailsCard
                    preImportChecksCard
                    importActionButton
                }
                .padding(.horizontal, 18)
                .padding(.bottom, 32)
            }
            .background(screenBackground())
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .task {
                guard !didPresentInitialBundlePicker else { return }
                didPresentInitialBundlePicker = true
                if let initialArchiveURL {
                    importZIPBundle(.success([initialArchiveURL]))
                    return
                }
                if let initialP12URL {
                    p12URL = initialP12URL
                    password = initialPassword
                    return
                }
                guard startsWithZIPImport else { return }
                await Task.yield()
                presentCertificatePicker(for: nil)
            }
            .onAppear {
                Task { await validateImportFiles() }
            }
            .onChange(of: p12URL) { _, _ in
                invalidateCertificateValidation()
                Task { await validateImportFiles() }
            }
            .onChange(of: provisionURL) { _, _ in
                invalidateCertificateValidation()
                Task { await validateImportFiles() }
            }
            .onChange(of: password) { _, _ in
                invalidateCertificateValidation()
                Task { await validateImportFiles() }
            }
            .onChange(of: deviceUDID) { _, _ in
                invalidateCertificateValidation()
                Task { await validateImportFiles() }
            }
            .onDisappear { cleanupTemporaryFiles() }
            .fileImporter(
                isPresented: pickerBinding,
                allowedContentTypes: allowedTypes(for: pickingTarget),
                allowsMultipleSelection: pickingTarget != nil
            ) { result in
                handlePickerResult(result)
            }
        }
    }

    private var pickerBinding: Binding<Bool> {
        Binding(
            get: { isPickerPresented },
            set: { if !$0 { isPickerPresented = false; pickingTarget = nil } })
    }

    private var importHeader: some View {
        HStack(spacing: 12) {
            Image(systemName: "key.horizontal.fill")
                .font(.system(size: 23, weight: .semibold))
                .foregroundStyle(Theme.accent)
                .frame(width: 52, height: 52)
                .background(
                    Theme.accent.opacity(0.14),
                    in: RoundedRectangle(cornerRadius: 17))
            VStack(alignment: .leading, spacing: 3) {
                Text("Add Certificate").font(.title2.bold())
                Text("Import a signing identity into your vault")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.top, 14)
    }

    private var identityFilesCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("IDENTITY FILES")
                .font(.caption2.weight(.bold)).tracking(1.1)
                .foregroundStyle(.secondary)
            filePickerRow(
                title: "Certificate (.p12)",
                file: p12URL,
                symbol: "key.fill"
            ) { presentCertificatePicker(for: .p12) }
            Divider()
            filePickerRow(
                title: "Profile (.mobileprovision)",
                file: provisionURL,
                symbol: "doc.badge.gearshape.fill"
            ) { presentCertificatePicker(for: .provision) }
            Button {
                presentCertificatePicker(for: nil)
            } label: {
                Label("Choose .zip bundle · auto-extract", systemImage: "archivebox.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.accent)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 3)
            }
            Text(
                "A profile is optional for storing a signing identity. When supplied, it is checked "
                    + "against the certificate before import. ZIP credential bundles are auto-detected."
            )
            .font(.caption2).foregroundStyle(.tertiary)
        }
        .padding(16)
        .cardStyle()
    }

    private var identityDetailsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("IDENTITY DETAILS")
                .font(.caption2.weight(.bold)).tracking(1.1)
                .foregroundStyle(.secondary)
            HStack(spacing: 8) {
                Group {
                    if revealsPassword {
                        TextField("PKCS#12 password", text: $password)
                    } else {
                        SecureField("PKCS#12 password", text: $password)
                    }
                }
                .textContentType(.password)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                Button("Paste") {
                    if let value = UIPasteboard.general.string { password = value }
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(Theme.accent)
                Button {
                    revealsPassword.toggle()
                } label: {
                    Image(systemName: revealsPassword ? "eye.slash" : "eye")
                        .foregroundStyle(.secondary)
                }
                .accessibilityLabel(revealsPassword ? "Hide password" : "Show password")
            }
            .padding(12)
            .background(
                .primary.opacity(0.055),
                in: RoundedRectangle(cornerRadius: 13))
            TextField("Optional nickname", text: $nickname)
                .padding(12)
                .background(
                    .primary.opacity(0.055),
                    in: RoundedRectangle(cornerRadius: 13))
        }
        .padding(16)
        .cardStyle()
    }

    private var preImportChecksCard: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("LIVE PRE-IMPORT CHECKS")
                .font(.caption2.weight(.bold))
                .tracking(1.1)
                .foregroundStyle(.secondary)
            validationBadge("Password Valid", state: passwordValid)
            validationBadge("Profile Matched", state: profileMatched)
            validationBadge("Device UDID Included", state: deviceIncluded)
        }
        .padding(16)
        .cardStyle()
    }

    private var importActionButton: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(Theme.danger)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        Theme.danger.opacity(0.1),
                        in: RoundedRectangle(cornerRadius: 14))
            }
            Button {
                Task { await performImport() }
            } label: {
                HStack {
                    if isImporting {
                        ProgressView()
                    } else {
                        Image(systemName: "checkmark.shield.fill")
                    }
                    Text(isImporting ? "Validating & Importing…" : "Import to Vault")
                }
                .font(.headline.weight(.bold))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
                .background(Theme.accent, in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(
                p12URL == nil || passwordValid != true
                    || (provisionURL != nil && profileMatched != true)
                    || isImporting
            )
            .opacity(
                p12URL == nil || passwordValid != true
                    || (provisionURL != nil && profileMatched != true) ? 0.45 : 1)
        }
    }

    private func filePickerRow(
        title: String, file: URL?, symbol: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .foregroundStyle(Theme.accent)
                    .frame(width: 20)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                    Text(file?.lastPathComponent ?? "Tap to choose a file")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                Image(systemName: file == nil ? "plus.circle" : "checkmark.circle.fill")
                    .foregroundStyle(file == nil ? Theme.secondary : Theme.success)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func validationBadge(_ title: String, state: Bool?) -> some View {
        HStack(spacing: 8) {
            Image(
                systemName: state == true
                    ? "checkmark.circle.fill"
                    : state == false ? "xmark.circle.fill" : "circle.dashed"
            )
            .foregroundStyle(
                state == true
                    ? Theme.success
                    : state == false ? Theme.warning : Theme.secondary)
            Text(title).font(.caption.weight(.medium))
            Spacer()
            Text(state == nil ? "Waiting for files" : state == true ? "Verified" : "Review")
                .font(.caption2).foregroundStyle(.secondary)
        }
    }

    /// Immediately invalidates in-flight checks and clears their verdicts.
    /// This runs synchronously with each selection/password change, before a
    /// replacement validation task can be scheduled.
    @MainActor
    func invalidateCertificateValidation() {
        _ = validationGeneration.begin()
        passwordValid = nil
        profileMatched = nil
        deviceIncluded = nil
    }

    @MainActor
    private func validateImportFiles() async {
        let generation = validationGeneration.begin()
        guard let p12URL else {
            passwordValid = nil
            profileMatched = nil
            deviceIncluded = nil
            return
        }
        do {
            let p12Maximum = min(
                AppEnvironment.maximumIncomingCredentialFileSize,
                Int64(PKCS12Identity.maximumImportSize))
            let profileMaximum = min(
                AppEnvironment.maximumIncomingCredentialFileSize,
                Int64(ProvisioningProfile.maximumImportSize))
            let importPassword = password
            let selectedDeviceUDID = deviceUDID
            let selectedProvisionURL = provisionURL
            let values = try await Task.detached(priority: .userInitiated) { () -> (Bool, Bool?, Bool?) in
                let p12 = try readCredentialFile(from: p12URL, maximumSize: p12Maximum)
                guard let identity = try? PKCS12Identity.importFrom(p12, password: importPassword) else {
                    return (false, nil, nil)
                }
                guard let selectedProvisionURL else { return (true, nil, nil) }
                let profileData = try readCredentialFile(
                    from: selectedProvisionURL,
                    maximumSize: profileMaximum)
                guard let profile = try? ProvisioningProfile.parse(profileData) else {
                    return (true, false, false)
                }
                let authorized =
                    (try? DeveloperCertificateAuthorizer.authorizes(
                        certificateDER: identity.certificateDER, in: profileData)) ?? false
                let teamMatched: Bool
                if let team = identity.teamIdentifier, !team.isEmpty,
                    !profile.teamIdentifiers.isEmpty
                {
                    teamMatched = profile.matches(teamIdentifier: team)
                } else {
                    teamMatched = false
                }
                let matched = authorized && teamMatched && profile.isValid()
                let included: Bool
                if !selectedDeviceUDID.isEmpty {
                    if profile.provisionsAllDevices {
                        included = true
                    } else {
                        let devices = profile.provisionedDevices ?? []
                        included = devices.contains {
                            $0.caseInsensitiveCompare(selectedDeviceUDID) == .orderedSame
                        }
                    }
                } else {
                    included = false
                }
                return (true, matched, included)
            }.value
            guard validationGeneration.isCurrent(generation) else { return }
            passwordValid = values.0
            profileMatched = values.1
            deviceIncluded = values.2
        } catch {
            guard validationGeneration.isCurrent(generation) else { return }
            passwordValid = false
            profileMatched = false
            deviceIncluded = false
        }
    }
}

/// Reads a credential file with a hard size ceiling.
func readCredentialFile(from url: URL, maximumSize: Int64) throws -> Data {
    let scoped = url.startAccessingSecurityScopedResource()
    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
    let values = try url.resourceValues(
        forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
    guard values.isRegularFile == true, values.isSymbolicLink != true else {
        throw SecurityScopedFileCopier.CopyError.notRegularFile
    }
    guard maximumSize >= 0, maximumSize < Int64(Int.max) else {
        throw SecurityScopedFileCopier.CopyError.exceedsMaximumSize
    }
    if let size = values.fileSize, Int64(size) > maximumSize {
        throw SecurityScopedFileCopier.CopyError.exceedsMaximumSize
    }
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    guard let data = try handle.read(upToCount: Int(maximumSize) + 1), !data.isEmpty else {
        throw SecurityScopedFileCopier.CopyError.missingOrUnreadable
    }
    guard Int64(data.count) <= maximumSize else {
        throw SecurityScopedFileCopier.CopyError.exceedsMaximumSize
    }
    return data
}

/// Prevents slower file/password checks from overwriting a newer selection.
struct CertificateImportValidationGeneration: Sendable {
    private(set) var value: UInt64 = 0

    mutating func begin() -> UInt64 {
        value &+= 1
        return value
    }

    func isCurrent(_ candidate: UInt64) -> Bool {
        value == candidate
    }
}
