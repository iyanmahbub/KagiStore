// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import KagiStoreNetwork
import Signing
import Storage
import SwiftData
import SwiftUI
import UIKit

/// Free Apple ID sign-in sheet with Anisette v3 server configuration and 2FA code prompt.
struct AppleIDSignInSheet: View {
    let container: AppContainer
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) var modelContext
    @Query(sort: \StoredAppleIDAccount.updatedAt, order: .reverse) var appleIDAccounts: [StoredAppleIDAccount]
    @AppStorage("deviceUDID") var deviceUDID = ""
    @AppStorage("anisetteServerMode") private var anisetteServerMode = "auto"
    @AppStorage("anisetteServerPresetIndex") private var anisetteServerPresetIndex = 0
    @AppStorage("anisetteCustomServerURL") private var customAnisetteServerURL = ""
    @AppStorage("anisetteServerSelection") private var anisetteServerSelection = "auto"
    @AppStorage("developerDeviceName") var developerDeviceName = "iPhone"

    @AppStorage("appleIDRememberedEmail") private var rememberedEmail = ""
    @State var email = ""
    @State var password = ""
    @State private var showPassword = false
    @State private var isUDIDExpanded = false
    @State var exportedP12Document: ExportedPKCS12Document?
    @State var signInStage = "Preparing secure sign-in…"
    @FocusState var focusedField: SignInField?

    enum SignInField: Hashable { case email, password }
    @State var anisetteURLString = ""
    @State var isSigningIn = false
    @State var showingAnisetteServerSheet = false
    @State var detectedClipboardUDID: String?
    @State var errorMessage: String?
    @State var udidEnrollmentMessage: String?
    @State var udidEnrollmentServer: UDIDEnrollmentServer?
    @State var udidEnrollmentBackgroundTask: UDIDEnrollmentBackgroundTask?
    @State var awaiting2FA = false
    @State var twoFactorCode = ""
    @State var twoFactorPromptMessage = "Enter the 6-digit code sent to your trusted device or phone."
    @State var twoFactorContinuation: CheckedContinuation<AppleIDVerificationAction, Never>?
    @State var currentStep = 1
    @State var signedInTeamName: String?
    @State var signedInTeamIdentifier: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    AppleIDSignInStepper(currentStep: currentStep)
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
                        Button {
                            Task { await preparePKCS12Export() }
                        } label: {
                            Label("Export signing certificate (.p12)", systemImage: "square.and.arrow.up")
                        }
                        Text("A 7-day profile is generated per app when signing and saved in Keychain.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                } else if currentStep == 2 {
                    Section("Verification") {
                        if awaiting2FA {
                            TextField("6-digit code", text: $twoFactorCode)
                                .keyboardType(.numberPad)
                                .textContentType(.oneTimeCode)
                                .onChange(of: twoFactorCode) { _, value in
                                    submitTwoFactorCodeIfComplete(value)
                                }
                            Text(twoFactorPromptMessage)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                            HStack {
                                Button("Verify") {
                                    submitTwoFactorCodeIfComplete(twoFactorCode)
                                }
                                .disabled(twoFactorCode.filter { $0.isASCII && $0.isNumber }.count != 6)
                                Spacer()
                                Button("Resend Code / Send via SMS") {
                                    twoFactorCode = ""
                                    awaiting2FA = false
                                    twoFactorContinuation?.resume(returning: .sendSMS)
                                    twoFactorContinuation = nil
                                }
                            }
                        } else {
                            ProgressView(value: 0.65) {
                                Text(signInStage)
                                    .font(.subheadline.weight(.medium))
                            }
                            .tint(AppTheme.accent)
                            .accessibilityLabel(signInStage)
                        }
                    }
                } else {
                    Section {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("Sign in with Apple ID")
                                .font(.title3.weight(.semibold))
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
                                    if showPassword {
                                        TextField("Password", text: $password)
                                    } else {
                                        SecureField("Password", text: $password)
                                    }
                                }
                                .textContentType(.password)
                                .textFieldStyle(.roundedBorder)
                                .focused($focusedField, equals: .password)
                                .submitLabel(.go)
                                .onSubmit { Task { await signIn() } }
                                Button {
                                    showPassword.toggle()
                                } label: {
                                    Image(systemName: showPassword ? "eye.slash" : "eye")
                                        .frame(width: 34, height: 34)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(showPassword ? "Hide password" : "Show password")
                            }
                            Toggle("Remember email on this device", isOn: Binding(
                                get: { rememberedEmail == email && !email.isEmpty },
                                set: { rememberedEmail = $0 ? email : "" }
                            ))
                            .font(.caption)
                            .tint(AppTheme.accent)
                        }
                        .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16))
                    } header: {
                        Text("Apple Developer Account")
                    } footer: {
                        Text("Your password is used only to authenticate with Apple and is never saved.")
                    }

                    Section("Anisette") {
                        Menu {
                            Button("Auto (Recommended)") { selectAnisetteServer("auto") }
                            Button("iloader · Mac") { selectAnisetteServer("iloader") }
                            Button("jkcoxson · Mac") { selectAnisetteServer("jkcoxson") }
                            Button("SideStore · Mac") { selectAnisetteServer("sidestore") }
                            Button("Custom HTTPS server…") { selectAnisetteServer("custom") }
                            Divider()
                            Button("Advanced server settings…") { showingAnisetteServerSheet = true }
                        } label: {
                            LabeledContent("Server", value: anisetteServerDisplayName)
                        }
                        if anisetteServerSelection == "custom" {
                            TextField("Custom HTTPS server URL", text: $anisetteURLString)
                                .textInputAutocapitalization(.never)
                                .keyboardType(.URL)
                                .autocorrectionDisabled()
                        }
                    }

                    Section {
                        DisclosureGroup(isExpanded: $isUDIDExpanded) {
                        HStack(spacing: 8) {
                            TextField("Device UDID", text: $deviceUDID)
                                .textInputAutocapitalization(.characters)
                                .autocorrectionDisabled()
                                .padding(.trailing, 24)
                                .overlay(alignment: .trailing) {
                                    if isValidDeviceUDID {
                                        Image(systemName: "checkmark.circle.fill")
                                            .foregroundStyle(.green)
                                            .transition(.scale.combined(with: .opacity))
                                    }
                                }
                        }
                        .animation(.spring(response: 0.25, dampingFraction: 0.7), value: isValidDeviceUDID)
                        if let detectedClipboardUDID, detectedClipboardUDID != deviceUDID {
                            Button {
                                applyPastedUDID([detectedClipboardUDID])
                                self.detectedClipboardUDID = nil
                            } label: {
                                Label("Paste Detected UDID", systemImage: "doc.on.clipboard")
                                    .font(.subheadline.weight(.semibold))
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(.green)
                        }
                        HStack {
                            PasteButton(payloadType: String.self, onPaste: applyPastedUDID)
                                .buttonStyle(.bordered)
                                .accessibilityLabel("Paste UDID from clipboard")
                            Button("Detect UDID automatically") {
                                Task { await startUDIDEnrollment() }
                            }
                            .buttonStyle(.bordered)
                            .disabled(udidEnrollmentServer != nil)
                            .accessibilityHint(
                                "Downloads a temporary enrollment profile. Install it from Settings to return "
                                    + "this device's UDID to KagiStore."
                            )
                        }
                        if let udidEnrollmentMessage {
                            Text(udidEnrollmentMessage)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        if let hostedHandoffURL = URL(string: "https://iyanmahbub.github.io/KagiStore/udid/") {
                            Link(destination: hostedHandoffURL) {
                                Label("Open HTTPS UDID handoff", systemImage: "safari")
                            }
                            .font(.footnote)
                        }
                        Text("Modern 24-character and legacy 40-character UDIDs are supported.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        } label: {
                            Label(isValidDeviceUDID ? "Device verified" : "Device UDID", systemImage: isValidDeviceUDID ? "checkmark.shield.fill" : "iphone")
                                .foregroundStyle(isValidDeviceUDID ? .green : .primary)
                                .font(.subheadline.weight(.semibold))
                        }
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
                    Button("Cancel") {
                        twoFactorContinuation?.resume(returning: .cancel)
                        twoFactorContinuation = nil
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if currentStep == 3 {
                        Button("Done") { dismiss() }
                            .tint(AppTheme.accent)
                    } else if currentStep == 1 {
                        Button {
                            Task { await signIn() }
                        } label: {
                            if isSigningIn { ProgressView() } else { Text("Continue") }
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
                AnisetteServerSheet(
                    container: container,
                    serverURLString: $anisetteURLString,
                    selectedPreset: $anisetteServerSelection
                )
            }
            .onReceive(NotificationCenter.default.publisher(for: .udidEnrollmentCompleted)
                .receive(on: DispatchQueue.main)) { notification in
                    guard let udid = notification.object as? String,
                          UDIDMatcher.isSupportedUDID(udid) else { return }
                    deviceUDID = udid
                    isUDIDExpanded = false
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                    udidEnrollmentMessage = "Device UDID received and saved securely."
                    errorMessage = nil
                    stopUDIDEnrollment()
                }
            .onDisappear { stopUDIDEnrollment() }
            .onAppear {
                if email.isEmpty { email = rememberedEmail }
                if anisetteServerSelection == "auto" {
                    switch anisetteServerMode {
                    case "custom", "selfHosted":
                        anisetteServerSelection = "custom"
                    case "preset":
                        let presetKeys = ["iloader", "jkcoxson", "sidestore"]
                        if presetKeys.indices.contains(anisetteServerPresetIndex) {
                            anisetteServerSelection = presetKeys[anisetteServerPresetIndex]
                        }
                    default:
                        break
                    }
                }
                if anisetteURLString.isEmpty {
                    if anisetteServerSelection == "custom", !customAnisetteServerURL.isEmpty {
                        anisetteURLString = customAnisetteServerURL
                    } else {
                        selectAnisetteServer(anisetteServerSelection)
                    }
                }
                if let clipboard = UIPasteboard.general.string,
                   let normalized = UDIDMatcher.normalizeUDID(clipboard),
                   UDIDMatcher.isSupportedUDID(normalized),
                   normalized != deviceUDID {
                    detectedClipboardUDID = normalized
                }
            }
            .task {
                if let saved = try? await container.vault.data(for: CertificateVaultKeys.deviceUDID),
                   let value = String(data: saved, encoding: .utf8),
                   UDIDMatcher.isSupportedUDID(value) {
                    deviceUDID = value
                }
            }
            .onChange(of: anisetteURLString) { _, value in
                if anisetteServerSelection == "custom" {
                    customAnisetteServerURL = value
                }
            }
            .onChange(of: email) { _, value in
                if !rememberedEmail.isEmpty { rememberedEmail = value }
            }
            .onChange(of: deviceUDID) { _, value in
                guard UDIDMatcher.isSupportedUDID(value) else { return }
                Task {
                    try? await container.vault.save(Data(value.utf8), for: CertificateVaultKeys.deviceUDID)
                }
            }
        }
    }
    private var anisetteServerDisplayName: String {
        switch anisetteServerSelection {
        case "iloader": "iloader · Mac"
        case "jkcoxson": "jkcoxson · Mac"
        case "sidestore": "SideStore · Mac"
        case "custom": "Custom HTTPS"
        default: "Auto (Recommended)"
        }
    }

    private var isValidDeviceUDID: Bool {
        UDIDMatcher.isSupportedUDID(deviceUDID)
    }

    func selectAnisetteServer(_ selection: String) {
        anisetteServerMode = selection
        switch selection {
        case "auto", "iloader":
            anisetteURLString = AnisetteServerCatalog.defaultURLString
        case "jkcoxson":
            anisetteURLString = AnisetteServerCatalog.jkcoxsonURLString
        case "sidestore":
            anisetteURLString = AnisetteServerCatalog.sideStoreURLString
        case "custom":
            anisetteURLString = customAnisetteServerURL
        default:
            anisetteURLString = AnisetteServerCatalog.defaultURLString
        }
    }

    func submitTwoFactorCodeIfComplete(_ value: String) {
        let code = String(value.filter { $0.isASCII && $0.isNumber }.prefix(6))
        guard code.count == 6, awaiting2FA, twoFactorContinuation != nil else { return }
        twoFactorCode = code
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        awaiting2FA = false
        twoFactorContinuation?.resume(returning: .verifyCode(code))
        twoFactorContinuation = nil
    }

}
