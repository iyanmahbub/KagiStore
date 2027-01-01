//
//  AppleIDSignInSheet.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
import UIKit
import KagiStoreKit

/// Apple ID sign-in through the native GrandSlam authorizer. Apple sessions
/// stay distinct from relay/provider accounts; the final step reports the
/// authenticated session without implying that portal issuance is available.
struct AppleIDSignInSheet: View {
    /// When the portal refused a stored session, the sheet opens on that
    /// account's email rather than an empty field: re-typing an address the app
    /// already knows is not part of signing in again.
    private let prefillEmail: String?

    init(prefillEmail: String? = nil) {
        self.prefillEmail = prefillEmail
    }

    @EnvironmentObject private var signingStore: SigningStore
    @EnvironmentObject private var settingsStore: SettingsStore
    @EnvironmentObject private var environment: AppEnvironment
    @Environment(\.dismiss) private var dismiss

    @AppStorage("appleIDRememberedEmail") private var rememberedEmail = ""
    @AppStorage("appleIDRememberEmail") private var rememberEmail = false

    @State private var email = ""
    @State private var password = ""
    @State private var code = ""
    @State private var currentStep = 1
    @State private var isSigningIn = false
    @State private var signInTask: Task<Void, Never>?
    @State private var errorMessage: String?
    @State private var showingAnisetteSheet = false
    @State private var selectedTeamIdentifier: String?
    /// The UDID a paired device reported, filled in on step 3 rather than typed.
    @State private var detectedUDID: String?

    private var nativeAuthorizationReadiness: NativeAppleAccountReadiness {
        signingStore.nativeAppleReadiness
    }

    private var anisetteSelectionTitle: String {
        let selection = settingsStore.anisetteServerURL?.absoluteString.lowercased()
        if selection == "auto" || selection == "default" {
            return "Saved endpoint pool (Auto)"
        }
        if let host = settingsStore.anisetteServerURL?.host {
            return host
        }
        return AnisetteServerCatalog.savedUserEndpoints().isEmpty
            ? "Not configured"
            : "Saved endpoint pool (Auto)"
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
                    Button("Cancel") { cancelSignIn() }
                }
            }
            .sheet(isPresented: $showingAnisetteSheet) {
                AnisetteServerSheet(
                    serverURLString: Binding(
                        get: { settingsStore.anisetteServerURL?.absoluteString ?? "" },
                        set: { settingsStore.anisetteServerURL = URL(string: $0) }
                    )
                )
                .kagiEnvironment()
            }
            .onDisappear {
                signInTask?.cancel()
                Task { await signingStore.cancelNativeAppleSignIn() }
            }
            .onAppear {
                if email.isEmpty {
                    let preferred = prefillEmail ?? signingStore.expiredAppleAccountEmail
                    email = preferred.flatMap { $0.isEmpty ? nil : $0 } ?? rememberedEmail
                }
                if prefillEmail != nil {
                    currentStep = 1
                } else if signingStore.nativeAppleSession != nil {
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
                startSignIn()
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
                Text(anisetteSelectionTitle)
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
                        "Apple authentication is stored in the device Keychain. Team IDs are checked and selected per account from Accounts. Empty inventories remain unconfirmed; imported certificate metadata is only a suggestion, not proof of membership."
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    Text(
                        "KagiStore can refresh the Developer Portal token while the saved Apple Account session remains valid. If the Apple Account session itself expires, sign in again from Accounts; the saved session remains unchanged until a new sign-in succeeds."
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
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

            deviceStep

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

    /// Device registration, filled from the paired device instead of a UDID the
    /// person has to find in Finder or on another screen.
    private var deviceStep: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Device", systemImage: "iphone.gen3")
                .font(.subheadline.weight(.medium))
            if let udid = detectedUDID {
                HStack(spacing: 10) {
                    Text(udid)
                        .font(.caption.monospaced())
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                    Spacer(minLength: 8)
                    Button("Copy") { UIPasteboard.general.string = udid }
                        .font(.caption.weight(.semibold))
                }
                Text("Register it in Devices before requesting a development profile that names it.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text("No paired device has reported a UDID yet. Pair a device, or paste its UDID in Devices.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button {
                Task { await detectUDID() }
            } label: {
                Label("Detect UDID automatically", systemImage: "dot.radiowaves.left.and.right")
                    .font(.subheadline)
            }
            .accessibilityIdentifier("appleID.detectUDID")
        }
        .padding(14)
        .cardStyle()
        .task {
            await detectUDID()
        }
    }

    /// Reads the paired-device records after a refresh; nothing is guessed.
    @MainActor
    private func detectUDID() async {
        if environment.pairingStore.records.isEmpty {
            await environment.pairingStore.reload()
        }
        // The UDID comes from a pairing record, which is the only place the
        // install knows a real device identifier rather than a bus address.
        detectedUDID =
            environment.pairingStore.records
            .first(where: { $0.deviceUDID.isEmpty == false })?.deviceUDID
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

    private func startSignIn() {
        guard signInTask == nil else { return }
        signInTask = Task { await signIn() }
    }

    private func cancelSignIn() {
        signInTask?.cancel()
        signInTask = nil
        Task { await signingStore.cancelNativeAppleSignIn() }
        password = ""
        code = ""
        dismiss()
    }

    @MainActor
    private func signIn() async {
        guard !isSigningIn else { return }
        isSigningIn = true
        errorMessage = nil
        defer {
            isSigningIn = false
            signInTask = nil
        }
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
