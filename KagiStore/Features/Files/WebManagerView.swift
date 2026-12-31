//
//  WebManagerView.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//

import KagiStoreKit
import SwiftUI

/// Explicitly started, credential-protected local-network file transfer.
struct WebManagerView: View {
    let rootDirectory: URL

    @Environment(\.dismiss) private var dismiss
    @State private var password = ""
    @State private var portText = "8080"
    @State private var runtime: LocalFileTransferRuntime?
    @State private var isRunning = false
    @State private var statusMessage: String?
    @State private var showStopConfirmation = false

    private var validPort: UInt16? {
        guard let value = UInt16(portText), value > 0 else { return nil }
        return value
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("Shared folder", value: rootDirectory.lastPathComponent)
                    TextField("Port", text: $portText)
                        .keyboardType(.numberPad)
                        .disabled(isRunning)
                    SecureField("Password (16+ characters)", text: $password)
                        .textContentType(.newPassword)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .disabled(isRunning)
                    LabeledContent("Username", value: "kagi")
                } header: {
                    Text("Connection")
                } footer: {
                    Text(
                        "The server shares only KagiStore's app-owned workspace. It does not expose other app containers or the iPhone file system."
                    )
                }

                Section {
                    if isRunning, let runtime {
                        Label("Web Manager is running", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                        LabeledContent("Address", value: "http://<iPhone-IP>:\(runtime.policy.port)")
                            .font(.system(.body, design: .monospaced))
                        Text(
                            "Find the iPhone's IP address in Settings → Wi-Fi → the connected network's info button → IP Address. On the same trusted Wi-Fi network, open the address above on your computer and sign in with username kagi and the password above."
                        )
                        .font(.footnote)
                        Button("Stop Web Manager", role: .destructive) {
                            showStopConfirmation = true
                        }
                    } else {
                        Button {
                            start()
                        } label: {
                            Label("Start Web Manager", systemImage: "network")
                        }
                        .disabled(password.count < 16 || validPort == nil)
                    }
                    if let statusMessage {
                        Text(statusMessage)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                } header: {
                    Text("Status")
                }

                Section {
                    Label("HTTP is not encrypted", systemImage: "exclamationmark.shield")
                        .foregroundStyle(.orange)
                    Text(
                        "Use this only on a trusted private network. The password and transferred files travel over HTTP without transport encryption. Stop the server immediately after the transfer. Do not use public Wi-Fi."
                    )
                    .font(.footnote)
                    Text(
                        "The server requires a password for file reads, uploads, deletes and WebDAV operations. The unauthenticated page itself exposes no workspace contents."
                    )
                    .font(.footnote)
                } header: {
                    Text("Security")
                }
            }
            .navigationTitle("Web Manager")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .confirmationDialog(
                "Stop Web Manager?",
                isPresented: $showStopConfirmation,
                titleVisibility: .visible
            ) {
                Button("Stop Server", role: .destructive) { stop() }
                Button("Keep Running", role: .cancel) {}
            } message: {
                Text("The computer will no longer be able to access the shared workspace.")
            }
            .onDisappear { stop() }
        }
    }

    private func start() {
        guard let port = validPort,
            let authorization = LocalFileTransferServer.Authorization.basic(
                username: "kagi", password: password)
        else {
            statusMessage = "Choose a valid port and a password of at least 16 characters."
            return
        }
        do {
            let policy = LocalFileTransferServer(
                port: port, realm: "KagiStore",
                authorization: authorization,
                maximumUploadBytes: 128 * 1_024 * 1_024)
            let created = try LocalFileTransferRuntime(
                rootDirectory: rootDirectory, policy: policy)
            try created.start()
            runtime = created
            isRunning = true
            statusMessage = "Server started. Keep KagiStore open during transfer."
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    private func stop() {
        runtime?.stop()
        runtime = nil
        isRunning = false
    }
}
