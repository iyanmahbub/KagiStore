// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import Signing
import Storage
import SwiftData
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Import sheet for `.p12` certificate + password + `.mobileprovision` profile.
struct ImportCertificateSheet: View {
    let container: AppContainer
    var startsWithZIPImport = false
    var initialArchiveURL: URL?
    @Environment(\.dismiss) var dismiss
    @Environment(\.modelContext) var modelContext
    @AppStorage("deviceUDID") var deviceUDID = ""
    @AppStorage("defaultP12Label") var defaultP12Label = ""

    @State var nickname = ""
    @State var password = ""
    @State var p12URL: URL?
    @State var provisionURL: URL?
    @State var pendingTempCopyURL: URL?
    @State var archiveExtractionDirectory: URL?
    @State var showingBundleImporter = false
    @State private var didPresentInitialBundlePicker = false
    @State var pickingTarget: PickerTarget?
    @State var isImporting = false
    @State var errorMessage: String?
    @State private var revealsPassword = false
    @State var passwordValid: Bool?
    @State private var profileMatched: Bool?
    @State private var deviceIncluded: Bool?

    enum PickerTarget: Identifiable, Equatable {
        case p12
        case provision
        var id: String { self == .p12 ? "p12" : "provision" }
    }

    var body: some View {
        NavigationStack {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(spacing: 12) {
                        Image(systemName: "key.horizontal.fill")
                            .font(.system(size: 23, weight: .semibold))
                            .foregroundStyle(.cyan)
                            .frame(width: 52, height: 52)
                            .background(.cyan.opacity(0.14), in: RoundedRectangle(cornerRadius: 17))
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Add Certificate").font(.title2.bold())
                            Text("Import a signing identity into your vault").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.top, 14)

                    VStack(alignment: .leading, spacing: 12) {
                        Text("IDENTITY FILES").font(.caption2.weight(.bold)).tracking(1.1).foregroundStyle(.secondary)
                        filePickerRow(
                            title: "Certificate (.p12)",
                            file: p12URL,
                            symbol: "key.fill"
                        ) { pickingTarget = .p12 }
                        Divider().overlay(.white.opacity(0.08))
                        filePickerRow(
                            title: "Profile (.mobileprovision)",
                            file: provisionURL,
                            symbol: "doc.badge.gearshape.fill"
                        ) { pickingTarget = .provision }
                        Button { pickingTarget = nil; showingBundleImporter = true } label: {
                            Label("Choose .zip bundle · auto-extract", systemImage: "archivebox.fill")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.cyan)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.top, 3)
                        }
                        Text(
                            "A ZIP may include a password sidecar; matching .p12 and profile files "
                                + "are detected automatically."
                        )
                            .font(.caption2).foregroundStyle(.tertiary)
                    }
                    .padding(16)
                    .vaultGlassSurface(cornerRadius: 22)

                    VStack(alignment: .leading, spacing: 12) {
                        Text("IDENTITY DETAILS").font(.caption2.weight(.bold)).tracking(1.1).foregroundStyle(.secondary)
                        HStack(spacing: 8) {
                            Group {
                                if revealsPassword { TextField("PKCS#12 password", text: $password) } else {
                                    SecureField("PKCS#12 password", text: $password)
                                }
                            }
                            .textContentType(.password)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            Button("Paste") { if let value = UIPasteboard.general.string { password = value } }
                                .font(.caption.weight(.semibold)).foregroundStyle(.cyan)
                            Button { revealsPassword.toggle() } label: {
                                Image(systemName: revealsPassword ? "eye.slash" : "eye")
                                    .foregroundStyle(.secondary)
                            }
                            .accessibilityLabel(revealsPassword ? "Hide password" : "Show password")
                        }
                        .padding(12)
                        .background(.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 13))
                        TextField("Optional nickname", text: $nickname)
                            .padding(12)
                            .background(.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 13))
                    }
                    .padding(16)
                    .vaultGlassSurface(cornerRadius: 22)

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
                    .vaultGlassSurface(cornerRadius: 22)

                    if let errorMessage {
                        Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote).foregroundStyle(.red).padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(.red.opacity(0.1), in: RoundedRectangle(cornerRadius: 14))
                    }

                    Button { Task { await performImport() } } label: {
                        HStack {
                            if isImporting { ProgressView().tint(.black) } else {
                                Image(systemName: "checkmark.shield.fill")
                            }
                            Text(isImporting ? "Validating & Importing…" : "Import to Vault")
                        }
                        .font(.headline.weight(.bold))
                        .foregroundStyle(.black)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                        .background(
                            LinearGradient(
                                colors: [.cyan, Color(red: 0.22, green: 0.79, blue: 0.74)],
                                startPoint: .leading,
                                endPoint: .trailing
                            ),
                            in: Capsule()
                        )
                        .shadow(color: .cyan.opacity(0.23), radius: 16, y: 7)
                    }
                    .buttonStyle(.plain)
                    .disabled(p12URL == nil || provisionURL == nil || isImporting)
                    .opacity(p12URL == nil || provisionURL == nil ? 0.45 : 1)
                }
                .padding(.horizontal, 18)
                .padding(.bottom, 32)
            }
            .background(Color(red: 0.035, green: 0.04, blue: 0.05).ignoresSafeArea())
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
            .fileImporter(
                isPresented: $showingBundleImporter,
                allowedContentTypes: allowedTypes(for: pickingTarget),
                allowsMultipleSelection: true
            ) { result in
                if pickingTarget != nil { handlePickedFile(result) } else {
                    importZIPBundle(result)
                }
            }
            .task {
                guard !didPresentInitialBundlePicker else { return }
                didPresentInitialBundlePicker = true
                if let initialArchiveURL { importZIPBundle(.success([initialArchiveURL])); return }
                guard startsWithZIPImport else { return }
                await Task.yield()
                showingBundleImporter = true
            }
            .onAppear {
                if nickname.isEmpty { nickname = defaultP12Label }
                Task { await validateImportFiles() }
            }
            .onChange(of: p12URL) { _, _ in Task { await validateImportFiles() } }
            .onChange(of: provisionURL) { _, _ in Task { await validateImportFiles() } }
            .onChange(of: password) { _, _ in Task { await validateImportFiles() } }
            .onChange(of: deviceUDID) { _, _ in Task { await validateImportFiles() } }
            .onDisappear { cleanupTemporaryFiles() }
        }
        .preferredColorScheme(.dark)
    }

    private func filePickerRow(title: String, file: URL?, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol).foregroundStyle(.cyan).frame(width: 20)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                    Text(file?.lastPathComponent ?? "Tap to choose a file")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                Image(systemName: file == nil ? "plus.circle" : "checkmark.circle.fill")
                    .foregroundStyle(file == nil ? Color.secondary : Color.green)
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
                .foregroundStyle(state == true ? .green : state == false ? .orange : .secondary)
            Text(title).font(.caption.weight(.medium))
            Spacer()
            Text(state == nil ? "Waiting for files" : state == true ? "Verified" : "Review")
                .font(.caption2).foregroundStyle(.secondary)
        }
    }

    @MainActor
    private func validateImportFiles() async {
        guard let p12URL, let provisionURL, !password.isEmpty else {
            passwordValid = nil
            profileMatched = nil
            deviceIncluded = nil
            return
        }
        do {
            let maximum = AppContainer.maximumIncomingCredentialFileSize
            let importPassword = password
            let selectedDeviceUDID = deviceUDID
            let values = try await Task.detached(priority: .userInitiated) {
                let p12 = try BoundedFileReader.read(from: p12URL, maximumSize: maximum)
                let profileData = try BoundedFileReader.read(from: provisionURL, maximumSize: maximum)
                guard let extracted = OCSPRevocationChecker.extractCertificatesFromPKCS12(
                    data: p12,
                    password: importPassword
                ), let profile = try? MobileProvisionParser.propertyList(from: profileData) else {
                    return (false, false, false)
                }
                let matched = MobileProvisionParser.authorizesDeveloperCertificate(extracted.leaf, in: profile)
                let included: Bool
                if let deviceUDID = UDIDMatcher.normalizeUDID(selectedDeviceUDID) {
                    let devices = profile["ProvisionedDevices"] as? [String] ?? []
                    let allDevices = profile["ProvisionsAllDevices"] as? Bool == true
                    included = allDevices || devices.contains { UDIDMatcher.normalizeUDID($0) == deviceUDID }
                } else {
                    included = false
                }
                return (true, matched, included)
            }.value
            passwordValid = values.0
            profileMatched = values.1
            deviceIncluded = values.2
        } catch {
            passwordValid = false
            profileMatched = false
            deviceIncluded = false
        }
    }
}
