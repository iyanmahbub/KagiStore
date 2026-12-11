// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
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
    @State var isCheckingServer = false
    @State var showingAnisetteServerSheet = false
    @State var serverHealth: AnisetteServerHealth?
    @State var serverHealthError: String?
    @State var serverLatencyMilliseconds: Int?
    @State var detectedClipboardUDID: String?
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
                if currentStep == 3 {
                    Section("Team") {
                        LabeledContent("Team name", value: signedInTeamName ?? "Developer Team")
                        LabeledContent("Team ID", value: signedInTeamIdentifier ?? "—")
                        Label("Apple ID connected and saved securely.", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                            .font(.footnote)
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

                    Section("Anisette Server") {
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
                        Text("Apple requires Mac-based Anisette servers since October 2026.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        HStack(spacing: 8) {
                            Text(activeAnisetteServerTitle)
                                .font(.subheadline.weight(.medium))
                            Spacer()
                            if serverHealth != nil {
                                Label("Online • \(serverLatencyMilliseconds ?? 0)ms", systemImage: "circle.fill")
                                    .font(.caption.weight(.semibold))
                                    .labelStyle(.titleAndIcon)
                                    .foregroundStyle(.green)
                            } else if let serverHealthError {
                                Label("Offline", systemImage: "circle.fill")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.red)
                                    .accessibilityHint(serverHealthError)
                            }
                        }
                        Button {
                            Task { await checkServerHealth() }
                        } label: {
                            HStack {
                                Label("Check Server", systemImage: "network.badge.shield.half.filled")
                                Spacer()
                                if isCheckingServer {
                                    ProgressView().controlSize(.small)
                                }
                            }
                        }
                        .disabled(
                            isCheckingServer
                                || anisetteURLString.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        )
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
                                Task { await detectUDIDFromPairingRecord() }
                            }
                            .buttonStyle(.bordered)
                            .accessibilityHint("Reads the device identifier from the latest imported pairing record.")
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
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if currentStep == 3 {
                        Button("Done") { dismiss() }
                            .tint(AppTheme.accent)
                    } else {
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
                AnisetteServerSheet(container: container, serverURLString: $anisetteURLString)
            }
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
            .alert(
                twoFactorSentViaSMS ? "SMS Verification Code" : "Two-Factor Authentication",
                isPresented: $awaiting2FA
            ) {
                TextField("6-digit code", text: $twoFactorCode)
                    .keyboardType(.numberPad)
                    .textContentType(.oneTimeCode)
                    .onChange(of: twoFactorCode) { _, value in
                        submitTwoFactorCodeIfComplete(value)
                    }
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
    private var isValidDeviceUDID: Bool {
        UDIDMatcher.isSupportedUDID(deviceUDID)
    }

    private var activeAnisetteServerTitle: String {
        switch anisetteServerSelection {
        case "iloader", "auto": "iloader"
        case "jkcoxson": "jkcoxson (Mac)"
        case "sidestore": "SideStore (new)"
        case "custom": "Custom Server"
        default: "Auto (Recommended)"
        }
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
        serverHealth = nil
        serverLatencyMilliseconds = nil
        serverHealthError = nil
    }

    func submitTwoFactorCodeIfComplete(_ value: String) {
        let code = String(value.filter(\.isNumber).prefix(6))
        guard code.count == 6, awaiting2FA, twoFactorContinuation != nil else { return }
        twoFactorCode = code
        awaiting2FA = false
        twoFactorContinuation?.resume(returning: code)
        twoFactorContinuation = nil
    }

}
