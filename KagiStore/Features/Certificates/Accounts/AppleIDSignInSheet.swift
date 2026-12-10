// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import Signing
import Storage
import SwiftData
import SwiftUI

/// Free Apple ID sign-in sheet with Anisette v3 server configuration and 2FA code prompt.
struct AppleIDSignInSheet: View {
    let container: AppContainer
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) var modelContext
    @Query(sort: \StoredAppleIDAccount.updatedAt, order: .reverse) var appleIDAccounts: [StoredAppleIDAccount]
    @AppStorage("deviceUDID") var deviceUDID = ""
    @AppStorage("anisetteServerMode") private var anisetteServerMode = "default"
    @AppStorage("anisetteServerPresetIndex") private var anisetteServerPresetIndex = 0
    @AppStorage("anisetteCustomServerURL") private var customAnisetteServerURL = ""
    @AppStorage("developerDeviceName") var developerDeviceName = "iPhone"

    @State var email = ""
    @State var password = ""
    @State var anisetteURLString = ""
    @State var isSigningIn = false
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

                    Section {
                        Menu {
                            ForEach(
                                Array(AnisetteServerCatalog.serverURLStrings.enumerated()),
                                id: \.offset
                            ) { index, server in
                                Button(anisetteServerTitle(at: index)) {
                                    anisetteURLString = server
                                    serverHealth = nil
                                    serverHealthError = nil
                                }
                            }
                        } label: {
                            Label(anisetteServerTitle(for: anisetteURLString), systemImage: "server.rack")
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
                        TextField("Device UDID", text: $deviceUDID)
                            .textInputAutocapitalization(.characters)
                            .autocorrectionDisabled()
                        PasteButton(payloadType: String.self, onPaste: applyPastedUDID)
                            .buttonStyle(.bordered)
                            .tint(AppTheme.accent)
                            .accessibilityLabel("Paste UDID from clipboard")
                        Text(
                            "Copy the hardware UDID from Finder or Apple Configurator; modern 24-character "
                                + "and legacy 40-character values are supported."
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    } header: {
                        Text("Provisioning & Anisette v3")
                    } footer: {
                        Text("""
    The live check requests usable machine headers, reports paired client information,
    and securely saves provisioning state in Keychain.
    Sign-in creates a local RSA keypair and CSR, registers this device UDID,
    and issues 7-day development profiles.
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
                guard anisetteURLString.isEmpty else { return }
                switch anisetteServerMode {
                case "custom", "selfHosted":
                    anisetteURLString = customAnisetteServerURL
                case "preset":
                    let presets = AnisetteServerCatalog.serverURLStrings
                    let index = presets.indices.contains(anisetteServerPresetIndex) ? anisetteServerPresetIndex : 0
                    anisetteURLString = presets[index]
                default:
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
}
