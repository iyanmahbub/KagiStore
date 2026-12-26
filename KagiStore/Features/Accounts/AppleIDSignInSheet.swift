//
//  AppleIDSignInSheet.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
import KagiStoreKit

/// Apple ID sign-in through the native GrandSlam authorizer. Apple sessions
/// stay distinct from relay/provider accounts; the final step reports the
/// authenticated session without implying that portal issuance is available.
struct AppleIDSignInSheet: View {
    @EnvironmentObject private var signingStore: SigningStore
    @EnvironmentObject private var settingsStore: SettingsStore
    @Environment(\.dismiss) private var dismiss

    @AppStorage("appleIDRememberedEmail") private var rememberedEmail = ""
    @AppStorage("appleIDRememberEmail") private var rememberEmail = false

    @State private var email = ""
    @State private var password = ""
    @State private var code = ""
    @State private var currentStep = 1
    @State private var isSigningIn = false
    @State private var errorMessage: String?
    @State private var showingAnisetteSheet = false
    @State private var selectedTeamIdentifier: String?

    private var nativeAuthorizationReadiness: NativeAppleAccountReadiness {
        signingStore.nativeAppleReadiness
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    AppleIDSignInStepper(currentStep: currentStep)
                        .padding(.top, 12)
                    switch currentStep {
                    case 1: accountStep
                    case 2: verificationStep
                    default: teamStep
                    }
                }
                .padding(.horizontal, 18)
                .padding(.bottom, 32)
            }
            .background(screenBackground())
            .navigationTitle("Sign in with Apple ID")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .sheet(isPresented: $showingAnisetteSheet) {
                AnisetteServerSheet(
                    serverURLString: Binding(
                        get: { settingsStore.anisetteServerURL?.absoluteString ?? "" },
                        set: { settingsStore.anisetteServerURL = URL(string: $0) }
                    ))
            }
            .onAppear {
                if email.isEmpty { email = rememberedEmail }
                if signingStore.nativeAppleSession != nil {
                    currentStep = 3
                    selectedTeamIdentifier = nil
                } else if let account = signingStore.account {
                    currentStep = 3
                    selectedTeamIdentifier = account.preferredTeamIdentifier
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    // MARK: - Step 1: account

    private var accountStep: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Account")
                .font(.title3.weight(.semibold))
            VStack(alignment: .leading, spacing: 10) {
                TextField("Apple ID", text: $email)
                    .keyboardType(.emailAddress)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .textContentType(.username)
                    .disabled(!nativeAuthorizationReadiness.isReady)
                Divider()
                SecureField("Password", text: $password)
                    .textContentType(.password)
                    .disabled(!nativeAuthorizationReadiness.isReady)
                Toggle("Remember email", isOn: $rememberEmail)
                    .font(.subheadline)
            }
            .padding(14)
            .cardStyle()

            anisetteRow

            if let errorMessage {
                VStack(alignment: .leading, spacing: 4) {
                    Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(Theme.danger)
                    if let remedy = AccountFailureRemedy.guidance(for: errorMessage) {
                        Text(remedy)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            PrimaryButton(
                title: isSigningIn ? "Signing in…" : "Sign in",
                systemImage: "person.badge.key",
                isEnabled: nativeAuthorizationReadiness.isReady
                    && !isSigningIn && !email.isEmpty && !password.isEmpty
            ) {
                Task { await signIn() }
            }

            if let readinessMessage = nativeAuthorizationReadiness.userMessage {
                Label(readinessMessage, systemImage: "lock.shield")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var anisetteRow: some View {
        HStack {
            Image(systemName: "server.rack")
                .foregroundStyle(Theme.accent)
            VStack(alignment: .leading, spacing: 2) {
                Text("Anisette server")
                    .font(.subheadline.weight(.medium))
                Text(settingsStore.anisetteServerURL?.host ?? "Not configured")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Change") { showingAnisetteSheet = true }
                .font(.subheadline)
        }
        .padding(14)
        .cardStyle()
    }

    // MARK: - Step 2: verification

    private var verificationStep: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Verification")
                .font(.title3.weight(.semibold))
            VStack(alignment: .leading, spacing: 10) {
                TextField("Verification code", text: $code)
                    .keyboardType(.numberPad)
                    .textContentType(.oneTimeCode)
                    .disabled(!nativeAuthorizationReadiness.isReady)
            }
            .padding(14)
            .cardStyle()

            Text(
                signingStore.nativeVerificationDelivery == .sms
                    ? "Apple sent a verification code by SMS."
                    : "Apple sent a code to your trusted devices."
            )
            .font(.caption)
            .foregroundStyle(.secondary)

            if let errorMessage {
                VStack(alignment: .leading, spacing: 4) {
                    Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(Theme.danger)
                    if let remedy = AccountFailureRemedy.guidance(for: errorMessage) {
                        Text(remedy)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            PrimaryButton(
                title: isSigningIn ? "Verifying…" : "Verify",
                systemImage: "number.circle",
                isEnabled: nativeAuthorizationReadiness.isReady
                    && !isSigningIn && !code.isEmpty
            ) {
                Task { await signIn() }
            }

            Button("Back") {
                currentStep = 1
                errorMessage = nil
            }
            .font(.subheadline)
        }
    }

    // MARK: - Step 3: team

    private var teamStep: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Team")
                .font(.title3.weight(.semibold))
            if let nativeSession = signingStore.nativeAppleSession {
                VStack(alignment: .leading, spacing: 10) {
                    Label(nativeSession.email, systemImage: "person.crop.circle.badge.checkmark")
                        .font(.subheadline.weight(.medium))
                    Text(
                        "Apple authentication is stored in the device Keychain. Full session refresh, Developer Portal team loading, and certificate issuance remain unavailable until their authenticated service contracts are verified."
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    Button("Check session refresh availability") {
                        Task { await signingStore.refreshNativeAppleSession() }
                    }
                    .font(.subheadline)
                }
                .padding(14)
                .cardStyle()
            } else if let account = signingStore.account {
                VStack(alignment: .leading, spacing: 10) {
                    Label(account.displayEmail, systemImage: "person.crop.circle.badge.checkmark")
                        .font(.subheadline.weight(.medium))
                    if account.teams.isEmpty {
                        Text("This account lists no development teams.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        Picker("Team", selection: teamBinding) {
                            ForEach(account.teams, id: \.identifier) { team in
                                Text(team.name).tag(team.identifier)
                            }
                        }
                        if let team = account.preferredTeam {
                            Text("Signing and issuance use \(team.name).")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(14)
                .cardStyle()
            }

            PrimaryButton(
                title: "Done", systemImage: "checkmark",
                isEnabled: signingStore.account != nil
                    || signingStore.nativeAppleSession != nil
            ) {
                dismiss()
            }

            Button(
                signingStore.nativeAppleSession == nil
                    ? "Sign out"
                    : "Remove native session from this device"
            ) {
                if signingStore.nativeAppleSession != nil {
                    Task { await signingStore.removeNativeAppleSessionLocally() }
                } else {
                    signingStore.signOut()
                }
                currentStep = 1
                password = ""
                code = ""
            }
            .font(.subheadline)
            .foregroundStyle(Theme.danger)
        }
    }

    private var teamBinding: Binding<String> {
        Binding(
            get: {
                signingStore.account?.preferredTeamIdentifier
                    ?? selectedTeamIdentifier
                    ?? signingStore.account?.teams.first?.identifier
                    ?? ""
            },
            set: { value in
                selectedTeamIdentifier = value
                signingStore.setPreferredTeam(value)
            })
    }

    // MARK: - Actions

    @MainActor
    private func signIn() async {
        guard !isSigningIn else { return }
        isSigningIn = true
        errorMessage = nil
        defer { isSigningIn = false }
        let enteredEmail = email
        await signingStore.signIn(
            email: email,
            password: password,
            code: code.isEmpty ? nil : code)
        if signingStore.nativeAppleSession != nil || signingStore.account != nil {
            if rememberEmail {
                rememberedEmail = enteredEmail
            } else {
                rememberedEmail = ""
            }
            currentStep = 3
            selectedTeamIdentifier = signingStore.account?.preferredTeamIdentifier
            password = ""
            code = ""
            return
        }
        if signingStore.verificationCodeRequired {
            password = ""
            currentStep = 2
            errorMessage = signingStore.lastError
            return
        }
        errorMessage = signingStore.lastError
    }
}
