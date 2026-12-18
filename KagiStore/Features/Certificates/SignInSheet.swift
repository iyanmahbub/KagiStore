import SwiftUI
import KagiStoreKit

/// Apple ID sign-in with an optional verification code step.
struct SignInSheet: View {
    @EnvironmentObject private var signingStore: SigningStore
    @Environment(\.dismiss) private var dismiss

    @State private var email = ""
    @State private var password = ""
    @State private var code = ""
    @State private var isWorking = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Apple ID", text: $email)
                        .keyboardType(.emailAddress)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField("Password", text: $password)
                } header: {
                    Text("Credentials")
                } footer: {
                    Text("KagiStore talks to the relay you configured in Settings, which performs the sign-in with your anisette server.")
                }

                if needsCode {
                    Section {
                        TextField("Verification code", text: $code)
                            .keyboardType(.numberPad)
                            .textContentType(.oneTimeCode)
                    } header: {
                        Text("Verification")
                    } footer: {
                        Text("Apple sent a code to your trusted devices.")
                    }
                }

                if let error = signingStore.lastError {
                    Section {
                        Text(error)
                            .font(.footnote)
                            .foregroundStyle(Theme.danger)
                    }
                }

                Section {
                    PrimaryButton(title: isWorking ? "Signing in…" : "Sign in",
                                  systemImage: "person.badge.key",
                                  isEnabled: !isWorking && !email.isEmpty && !password.isEmpty) {
                        Task {
                            isWorking = true
                            await signingStore.signIn(email: email,
                                                      password: password,
                                                      code: code.isEmpty ? nil : code)
                            isWorking = false
                            if signingStore.account != nil {
                                dismiss()
                            }
                        }
                    }
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                }
            }
            .navigationTitle("Sign in")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    /// The store asks for a code when the relay reports one is required.
    private var needsCode: Bool {
        signingStore.lastError?.localizedDescription.contains("verification code") == true
    }
}
