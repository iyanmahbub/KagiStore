// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import Signing
import Storage
import SwiftData
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Free Apple ID sign-in sheet with Anisette v3 server configuration and 2FA code prompt.
struct AppleIDSignInSheet: View {
    let container: AppContainer
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) var modelContext
    @Query(sort: \StoredAppleIDAccount.updatedAt, order: .reverse) var appleIDAccounts: [StoredAppleIDAccount]
    @AppStorage("deviceUDID") var deviceUDID = ""
    @AppStorage("anisetteServerMode") var anisetteServerMode = "default"
    @AppStorage("anisetteServerPresetIndex") private var anisetteServerPresetIndex = 0
    @AppStorage("anisetteCustomServerURL") private var customAnisetteServerURL = ""
    @AppStorage("developerDeviceName") var developerDeviceName = "iPhone"

    @AppStorage("appleIDRememberedEmail") private var rememberedEmail = ""
    @State var email = ""
    @State var password = ""
    @State private var showPassword = false
    @State private var showUDIDDetails = false
    @State private var rememberEmail = false
    @State var exportedP12Document: ExportedPKCS12Document?
    @State var signInStage = "Preparing secure sign-in…"
    @FocusState var focusedField: SignInField?

    enum SignInField: Hashable { case email, password }

    private var isValidDeviceUDID: Bool {
        UDIDMatcher.isSupportedUDID(deviceUDID)
    }

    @State var anisetteURLString = ""
    @State var isSigningIn = false
    @State var needsUDIDEnrollment = false
    @State var deviceLookupUnavailable = false
    @State var isStartingUDIDEnrollment = false
    @State var enrollmentMessage: String?
    @State var udidEnrollmentServer: UDIDEnrollmentServer?
    @State var udidEnrollmentBackgroundTask: UDIDEnrollmentBackgroundTask?
    @State var isCheckingServer = false
    @State var showingAnisetteServerSheet = false
    @State var serverHealth: AnisetteServerHealth?
    @State var serverHealthError: String?
    @State var errorMessage: String?
    @State var awaiting2FA = false
    @State var twoFactorSentViaSMS = false
    @State var twoFactorCode = ""
    @State var twoFactorContinuation: CheckedContinuation<String?, Never>?
    @State var currentStep = 1
    @State var signedInTeamName: String?
    @State var signedInTeamIdentifier: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    AppleIDSignInStepper(currentStep: currentStep)
                }
                if currentStep == 2 {
                    Section {
                        ProgressView(value: 0.62) {
                            Text(signInStage).font(.subheadline.weight(.medium))
                        }
                        .tint(AppTheme.accent)
                    }
                }
                if currentStep == 3 {
                    Section("Team") {
                        LabeledContent("Team name", value: signedInTeamName ?? "Developer Team")
                        HStack {
                            Label("Free Developer", systemImage: "person.crop.circle.badge.checkmark")
                                .font(.subheadline.weight(.semibold))
                                .padding(.horizontal, 10).padding(.vertical, 6)
                                .background(.blue.opacity(0.12), in: Capsule())
                            Spacer()
                            Text(signedInTeamIdentifier ?? "—")
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                        }
                        Label("Apple ID connected and saved securely.", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                            .font(.footnote)
                        Button { Task { await preparePKCS12Export() } } label: {
                            Label("Export signing certificate (.p12)", systemImage: "square.and.arrow.up")
                        }
                        Text("A 7-day profile is generated for each app when you sign it.")
                            .font(.footnote).foregroundStyle(.secondary)
                        if needsUDIDEnrollment {
                            Button {
                                Task { await startUDIDEnrollment() }
                            } label: {
                                HStack {
                                    Label("Detect UDID automatically", systemImage: "iphone.radiowaves.left.and.right")
                                    Spacer()
                                    if isStartingUDIDEnrollment { ProgressView().controlSize(.small) }
                                }
                            }
                            .disabled(isStartingUDIDEnrollment)
                            Text("Apple has no registered iPhone or iPad for this team. "
                                + "Install the temporary profile in Settings to return this device UDID.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        if deviceLookupUnavailable {
                            Text("Apple sign-in succeeded, but the device list could not be checked. "
                                + "Enter or paste a UDID below, then retry detection after refreshing the account.")
                                .font(.caption).foregroundStyle(.orange)
                        }
                        if let enrollmentMessage {
                            Text(enrollmentMessage)
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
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
                                    if showPassword { TextField("Password", text: $password) }
                                    else { SecureField("Password", text: $password) }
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
                    if currentStep == 3 {
                        Button("Done") {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            dismiss()
                        }
                        .tint(AppTheme.accent)
                        } else {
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
            .animation(.snappy(duration: 0.28), value: currentStep)
            .sheet(isPresented: $showingAnisetteServerSheet) {
                AnisetteServerSheet(container: container, serverURLString: $anisetteURLString)
            }
            .onAppear {
                if email.isEmpty { email = rememberedEmail }
                rememberEmail = !rememberedEmail.isEmpty
                showUDIDDetails = !isValidDeviceUDID
                guard anisetteURLString.isEmpty else { return }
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
