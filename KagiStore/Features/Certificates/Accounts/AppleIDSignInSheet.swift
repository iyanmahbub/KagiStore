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

    @State var email = ""
    @State var password = ""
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
                        LabeledContent("Team ID", value: signedInTeamIdentifier ?? "—")
                        Label("Apple ID connected and saved securely.", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                            .font(.footnote)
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
                            ProgressView("Contacting Apple…")
                        }
                    }
                } else {
                    Section("Apple Developer Account") {
                        TextField("Apple ID Email", text: $email)
                            .textInputAutocapitalization(.never)
                            .keyboardType(.emailAddress)
                            .autocorrectionDisabled()
                        SecureField("Password", text: $password)
                            .textContentType(.password)
                    }

                    Section("Anisette") {
                        Picker("Server", selection: $anisetteServerSelection) {
                            Text("Auto (Recommended)").tag("auto")
                            Text("iloader").tag("iloader")
                            Text("jkcoxson (Mac)").tag("jkcoxson")
                            Text("SideStore (new)").tag("sidestore")
                            Text("Custom Server...").tag("custom")
                        }
                        .onChange(of: anisetteServerSelection) { _, selection in
                            selectAnisetteServer(selection)
                        }
                        if anisetteServerSelection == "custom" {
                            TextField("Custom HTTPS server URL", text: $anisetteURLString)
                                .textInputAutocapitalization(.never)
                                .keyboardType(.URL)
                                .autocorrectionDisabled()
                        }
                        Button {
                            showingAnisetteServerSheet = true
                        } label: {
                            Label("Server Settings", systemImage: "gearshape")
                        }
                    }

                    Section("UDID") {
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
                        Text("Modern 24-character and legacy 40-character UDIDs are supported.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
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
                    udidEnrollmentMessage = "Device UDID received and saved securely."
                    errorMessage = nil
                    stopUDIDEnrollment()
                }
            .onDisappear { stopUDIDEnrollment() }
            .onAppear {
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
            .onChange(of: deviceUDID) { _, value in
                guard UDIDMatcher.isSupportedUDID(value) else { return }
                Task {
                    try? await container.vault.save(Data(value.utf8), for: CertificateVaultKeys.deviceUDID)
                }
            }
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
        awaiting2FA = false
        twoFactorContinuation?.resume(returning: .verifyCode(code))
        twoFactorContinuation = nil
    }

}
