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
    @Query(sort: \StoredAppleIDAccount.updatedAt, order: .reverse) private var appleIDAccounts: [StoredAppleIDAccount]
    @AppStorage("deviceUDID") private var deviceUDID = ""
    @AppStorage("anisetteServerMode") private var anisetteServerMode = "default"
    @AppStorage("anisetteCustomServerURL") private var customAnisetteServerURL = ""

    @State private var email = ""
    @State private var password = ""
    @State private var anisetteURLString = ""
    @State private var isSigningIn = false
    @State private var isCheckingServer = false
    @State private var serverHealth: AnisetteServerHealth?
    @State private var serverHealthError: String?
    @State private var errorMessage: String?
    @State private var awaiting2FA = false
    @State private var twoFactorSentViaSMS = false
    @State private var twoFactorCode = ""
    @State private var twoFactorContinuation: CheckedContinuation<String?, Never>?

    private struct PersistableAccount {
        let credentials: AppleIDDeveloperCredentials
        let storedAccount: StoredAppleIDAccount
        let isNewAccount: Bool
    }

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
                    Menu("Known Anisette Servers") {
                        ForEach(
                            Array(AnisetteServerCatalog.serverURLStrings.enumerated()),
                            id: \.offset
                        ) { index, server in
                            Button(index == 0 ? "Recommended" : "Alternate \(index)") {
                                anisetteURLString = server
                                serverHealth = nil
                                serverHealthError = nil
                            }
                        }
                    }
                    TextField("Anisette v3 Server URL", text: $anisetteURLString)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                        .autocorrectionDisabled()
                    Button {
                        Task { await checkServerHealth() }
                    } label: {
                        HStack {
                            Label("Check Server", systemImage: "network.badge.shield.half.filled")
                            Spacer()
                            if isCheckingServer { ProgressView().controlSize(.small) } else if serverHealth != nil {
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
                guard anisetteURLString.isEmpty else { return }
                switch anisetteServerMode {
                case "custom", "selfHosted":
                    anisetteURLString = customAnisetteServerURL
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

    @MainActor
    private func signIn() async {
        isSigningIn = true
        errorMessage = nil
        defer { isSigningIn = false }
        guard let serverURL = anisetteServerURLFromInput() else {
            errorMessage = "Enter an HTTPS Anisette server URL with a valid host and no query or fragment."
            return
        }
        let existingRecord = await AnisetteRecordVault.load(serverURL: serverURL, vault: container.vault)
        do {
            let (credentials, updatedRecord) = try await container.appleIDSigner.authenticateAndPrepareIdentity(
                appleIDEmail: email,
                password: password,
                deviceUDID: deviceUDID,
                anisetteServerURL: serverURL,
                existingAnisetteRecord: existingRecord
            ) { sentViaSMS in
                await requestTwoFactorCode(sentViaSMS: sentViaSMS)
            }
            try await persistCredentialSession(
                credentials,
                updatedRecord: updatedRecord,
                serverURL: serverURL
            )
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    @MainActor
    private func persistCredentialSession(
        _ credentials: AppleIDDeveloperCredentials,
        updatedRecord: AnisetteProvisioningRecord,
        serverURL: URL
    ) async throws {
        try await AnisetteRecordVault.save(updatedRecord, serverURL: serverURL, vault: container.vault)
        let account = makePersistableAccount(credentials)
        let encoded = try JSONEncoder().encode(account.credentials)
        try await container.vault.save(encoded, for: CertificateVaultKeys.appleIDCredentials(account.storedAccount.id))
        if account.isNewAccount { modelContext.insert(account.storedAccount) }
        try modelContext.save()
    }

    @MainActor
    private func makePersistableAccount(
        _ credentials: AppleIDDeveloperCredentials
    ) -> PersistableAccount {
        var persistedCredentials = credentials
        let summary = credentials.summary
        let existingAccount = appleIDAccounts.first {
            $0.appleIDEmail.caseInsensitiveCompare(summary.appleIDEmail) == .orderedSame
                && $0.teamIdentifier == summary.teamIdentifier
        }
        let accountID = existingAccount?.id ?? summary.id
        persistedCredentials.summary.id = accountID
        guard let existingAccount else {
            let newAccount = StoredAppleIDAccount(
                id: accountID,
                appleIDEmail: summary.appleIDEmail,
                teamIdentifier: summary.teamIdentifier,
                teamName: summary.teamName,
                certificateSerialNumber: summary.certificateSerialNumber,
                expirationDate: summary.expirationDate,
                registeredAppIDCount: summary.registeredAppIDCount,
                maxWeeklyAppIDs: summary.maxWeeklyAppIDs,
                anisetteServerURL: summary.anisetteServerURL
            )
            return PersistableAccount(
                credentials: persistedCredentials,
                storedAccount: newAccount,
                isNewAccount: true
            )
        }
        existingAccount.appleIDEmail = summary.appleIDEmail
        existingAccount.teamIdentifier = summary.teamIdentifier
        existingAccount.teamName = summary.teamName
        existingAccount.certificateSerialNumber = summary.certificateSerialNumber
        existingAccount.expirationDate = summary.expirationDate
        existingAccount.registeredAppIDCount = summary.registeredAppIDCount
        existingAccount.maxWeeklyAppIDs = summary.maxWeeklyAppIDs
        existingAccount.anisetteServerURL = summary.anisetteServerURL
        existingAccount.updatedAt = .now
        return PersistableAccount(
            credentials: persistedCredentials,
            storedAccount: existingAccount,
            isNewAccount: false
        )
    }

    @MainActor
    private func checkServerHealth() async {
        guard !isCheckingServer else { return }
        isCheckingServer = true
        serverHealth = nil
        serverHealthError = nil
        defer { isCheckingServer = false }

        guard let serverURL = anisetteServerURLFromInput() else {
            serverHealthError = "Enter an HTTPS Anisette server URL with a valid host and no query or fragment."
            return
        }
        let existingRecord = await AnisetteRecordVault.load(
            serverURL: serverURL,
            vault: container.vault
        )
        do {
            let result = try await container.appleIDSigner.checkAnisetteServer(
                serverURL: serverURL,
                existingRecord: existingRecord
            )
            try await AnisetteRecordVault.save(
                result.updatedRecord,
                serverURL: serverURL,
                vault: container.vault
            )
            serverHealth = result.health
        } catch {
            serverHealthError = error.localizedDescription
        }
    }

    private func anisetteServerURLFromInput() -> URL? {
        let value = anisetteURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: value),
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == "https",
              let host = components.host, !host.isEmpty,
              components.user == nil,
              components.password == nil,
              components.query == nil,
              components.fragment == nil else {
            return nil
        }
        return url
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
