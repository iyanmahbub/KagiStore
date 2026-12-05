// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreDomain
import LocalAuthentication
import Signing
import Storage
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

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
                    Text("""
    Generates Anisette v3 headers, creates a local 2048-bit RSA keypair and CSR,
    registers this device UDID, and issues 7-day development profiles.
    """)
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
