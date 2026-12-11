// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import Signing
import Storage
import SwiftData
import SwiftUI
import UIKit
import UniformTypeIdentifiers

extension AppleIDSignInSheet {
    var body: some View {
        NavigationStack {
            Form {
                if isSigningIn || hasSignInProgress {
                    signInProgressSection
                }
                if currentStep == 3 {
                    AppleIDSignedInTeamSection(
                        teamName: signedInTeamName ?? "Developer Team",
                        teamIdentifier: signedInTeamIdentifier ?? "—",
                        needsUDIDEnrollment: needsUDIDEnrollment,
                        deviceLookupUnavailable: deviceLookupUnavailable,
                        isStartingUDIDEnrollment: isStartingUDIDEnrollment,
                        enrollmentMessage: enrollmentMessage,
                        onExportCertificate: { Task { await preparePKCS12Export() } },
                        onStartUDIDEnrollment: { Task { await startUDIDEnrollment() } }
                    )
                } else {
                    Section {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("Sign in with Apple ID").font(.title3.weight(.semibold))
                            TextField("Email or Apple ID", text: $email)
                                .textContentType(.username)
                                .keyboardType(.emailAddress)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .textFieldStyle(.roundedBorder)
                                .focused($focusedField, equals: .email)
                                .submitLabel(.next)
                                .onSubmit { focusedField = .password }
                            HStack(spacing: 8) {
                                Group {
                                    if showPassword { TextField("Password", text: $password) } else {
                                        SecureField("Password", text: $password)
                                    }
                                }
                                .textContentType(.password)
                                .textFieldStyle(.roundedBorder)
                                .focused($focusedField, equals: .password)
                                .submitLabel(.go)
                                .onSubmit { Task { await signIn() } }
                                Button { showPassword.toggle() } label: {
                                    Image(systemName: showPassword ? "eye.slash" : "eye")
                                        .frame(width: 34, height: 34)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(showPassword ? "Hide password" : "Show password")
                            }
                            Toggle("Remember email on this device", isOn: $rememberEmail)
                                .font(.caption).tint(AppTheme.accent)
                        }
                        .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16))
                    } header: { Text("Apple Developer Account") } footer: {
                        Text("Your password is used only to authenticate with Apple and is never saved.")
                    }
                    certificateReplacementSection

                    Section {
                        Menu {
                            Button("Auto (Recommended)") { selectAnisetteServer("auto") }
                            Button("iloader · Mac") { selectAnisetteServer("iloader") }
                            Button("jkcoxson · Mac") { selectAnisetteServer("jkcoxson") }
                            Button("SideStore · Mac") { selectAnisetteServer("sidestore") }
                            Button("Custom HTTPS server…") { showingAnisetteServerSheet = true }
                            Divider()
                            Button("Advanced settings & QR scan…") { showingAnisetteServerSheet = true }
                        } label: {
                            LabeledContent("Anisette server", value: anisetteServerTitle(for: anisetteURLString))
                        }
                        TextField("Anisette v3 Server URL", text: $anisetteURLString)
                            .textInputAutocapitalization(.never)
                            .keyboardType(.URL)
                            .autocorrectionDisabled()
                        Button {
                            showingAnisetteServerSheet = true
                        } label: {
                            Label("Manage Servers & Scan QR", systemImage: "qrcode.viewfinder")
                        }
                        Button {
                            Task { await checkServerHealth() }
                        } label: {
                            HStack {
                                Label("Check Server", systemImage: "network.badge.shield.half.filled")
                                Spacer()
                                if isCheckingServer {
                                    ProgressView().controlSize(.small)
                                } else if serverHealth != nil {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundStyle(.green)
                                }
                            }
                        }
                        .disabled(
                            isCheckingServer
                                || anisetteURLString.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        )
                        if let serverHealth {
                            LabeledContent("Protocol", value: serverHealth.protocolVersion.uppercased())
                            LabeledContent(
                                "Machine headers",
                                value: serverHealth.hasMachineHeaders ? "Available" : "Missing"
                            )
                            Text(serverHealth.clientInfo)
                                .font(.caption2.monospaced())
                                .textSelection(.enabled)
                            Text(serverHealth.userAgent)
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                        }
                        if let serverHealthError {
                            Text(serverHealthError)
                                .font(.footnote)
                                .foregroundStyle(.red)
                        }
                        DisclosureGroup(isExpanded: $showUDIDDetails) {
                            TextField("Device UDID", text: $deviceUDID)
                                .textInputAutocapitalization(.characters)
                                .autocorrectionDisabled()
                                .textFieldStyle(.roundedBorder)
                            PasteButton(payloadType: String.self, onPaste: applyPastedUDID)
                                .buttonStyle(.bordered)
                                .tint(AppTheme.accent)
                                .accessibilityLabel("Paste UDID from clipboard")
                            if let handoffURL = URL(string: "https://iyanmahbub.github.io/KagiStore/udid/") {
                                Link(destination: handoffURL) {
                                    Label("Open HTTPS UDID handoff", systemImage: "safari")
                                }
                            }
                            Text("Modern 24-character and legacy 40-character UDIDs are supported.")
                                .font(.caption).foregroundStyle(.secondary)
                        } label: {
                            Label(isValidDeviceUDID ? "Device verified" : "Device UDID",
                                  systemImage: isValidDeviceUDID ? "checkmark.shield.fill" : "iphone")
                                .foregroundStyle(isValidDeviceUDID ? .green : .primary)
                                .font(.subheadline.weight(.semibold))
                        }
                    } header: {
                        Text("Provisioning & Anisette v3")
                    } footer: {
                        Text("""
    The live check requests usable machine headers, reports paired client information,
    and securely saves provisioning state in Keychain.
    Sign-in creates a local RSA keypair and CSR. A registered or paired device UDID is
    detected automatically; otherwise you can install a temporary localhost profile.
    """)
                    }
                }

                if let errorMessage, !signInProgress.hasFailure {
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
                    if currentStep == 3 {
                        Button("Done") {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            dismiss()
                        }
                        .tint(AppTheme.accent)
                    } else if !signInProgress.hasFailure {
                        Button {
                            Task { await signIn() }
                        } label: {
                            if isSigningIn { ProgressView() } else { Text("Sign In") }
                        }
                        .disabled(email.isEmpty || password.isEmpty || isSigningIn)
                        .tint(AppTheme.accent)
                    }
                }
            }
            .fileExporter(
                isPresented: Binding(
                    get: { exportedP12Document != nil },
                    set: { if !$0 { exportedP12Document = nil } }
                ),
                document: exportedP12Document,
                contentType: .pkcs12,
                defaultFilename: "KagiStore-AppleID.p12"
            ) { result in
                if case .failure(let error) = result { errorMessage = error.localizedDescription }
                exportedP12Document = nil
            }
            .animation(
                reduceMotion ? .easeInOut(duration: 0.12) : .spring(response: 0.42, dampingFraction: 0.78),
                value: currentStep
            )
            .sheet(isPresented: $showingAnisetteServerSheet) {
                AnisetteServerSheet(container: container, serverURLString: $anisetteURLString)
            }
            .onAppear {
                if email.isEmpty { email = rememberedEmail }
                rememberEmail = !rememberedEmail.isEmpty
                showUDIDDetails = !isValidDeviceUDID
                if !anisetteURLString.isEmpty {
                    anisetteURLString = AnisetteServerCatalog.migratedEndpoint(anisetteURLString)
                    return
                }
                switch anisetteServerMode {
                case "custom", "selfHosted":
                    anisetteURLString = customAnisetteServerURL
                case "preset":
                    let presets = AnisetteServerCatalog.serverURLStrings
                    let index = presets.indices.contains(anisetteServerPresetIndex) ? anisetteServerPresetIndex : 0
                    anisetteURLString = presets[index]
                case "auto", "default", "":
                    anisetteURLString = AnisetteServerCatalog.resolvedURL(forSelection: "auto")?.absoluteString
                        ?? AnisetteServerCatalog.defaultURLString
                default:
                    anisetteURLString = AnisetteServerCatalog.defaultURLString
                }
            }
            .task {
                if let stored = try? await container.vault.data(for: CertificateVaultKeys.deviceUDID),
                   let value = String(data: stored, encoding: .utf8),
                   UDIDMatcher.isSupportedUDID(value) {
                    deviceUDID = value
                    showUDIDDetails = false
                } else if let recoveredUDID = await container.populateDeviceUDIDFromPairingRecordIfMissing() {
                    deviceUDID = recoveredUDID
                    showUDIDDetails = false
                }
            }
            .onChange(of: email) { _, value in
                if rememberEmail { rememberedEmail = value }
            }
            .onChange(of: rememberEmail) { _, enabled in
                rememberedEmail = enabled ? email : ""
            }
            .onChange(of: deviceUDID) { _, value in
                guard let normalized = UDIDMatcher.normalizeUDID(value),
                      UDIDMatcher.isSupportedUDID(normalized) else { return }
                deviceUDID = normalized
                needsUDIDEnrollment = false
                Task {
                    try? await container.vault.save(Data(normalized.utf8), for: CertificateVaultKeys.deviceUDID)
                    if udidEnrollmentServer != nil { await stopUDIDEnrollment() }
                }
            }
            .onChange(of: anisetteURLString) { _, value in
                if anisetteServerMode == "custom" { customAnisetteServerURL = value }
            }
            .onDisappear { Task { await stopUDIDEnrollment() } }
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
}
