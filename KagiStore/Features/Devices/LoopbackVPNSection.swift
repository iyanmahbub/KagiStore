//
//  LoopbackVPNSection.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//

import SwiftUI
import KagiStoreKit

/// Manages the local-only WireGuard-compatible loopback responder.
/// This is a VPN handoff for reaching this iPhone's loopback services; it is
/// not a remote-device tunnel or an app-install transport.
struct LoopbackVPNSection: View {
    @State private var server = LoopbackTunnelServer()
    @State private var status: LoopbackTunnelServer.Status = .stopped
    @State private var profileURL: URL?
    @State private var isWorking = false
    @State private var errorMessage: String?

    var body: some View {
        Section {
            HStack {
                Label(statusTitle, systemImage: status.isRunning ? "checkmark.circle.fill" : "network")
                Spacer()
                if isWorking { ProgressView().controlSize(.small) }
            }

            if status.isRunning {
                Button("Stop loopback responder", systemImage: "stop.circle") {
                    Task {
                        isWorking = true
                        await server.stop()
                        status = await server.status()
                        isWorking = false
                        profileURL = nil
                    }
                }
                .disabled(isWorking)
            } else {
                Button("Start loopback responder", systemImage: "play.circle") {
                    Task { await startResponder() }
                }
                .disabled(isWorking)
            }

            if let profileURL {
                ShareLink(item: profileURL) {
                    Label("Share WireGuard profile", systemImage: "square.and.arrow.up")
                }
                .accessibilityIdentifier("pairing.loopback.share-profile")
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("Local loopback VPN")
        } footer: {
            Text(
                "The profile contains a private client key. Import it only into a VPN client on this same iPhone. This responder reflects the configured loopback IPv4 route only; it is not an internet VPN, does not connect to another device, and does not enable app installation."
            )
        }
        .task {
            status = await server.status()
        }
    }

    private var statusTitle: String {
        switch status {
        case .stopped: "Responder stopped"
        case .starting: "Starting responder"
        case .listening: "Listening on 127.0.0.1:51820"
        case .portInUse: "Local UDP port is in use"
        case .failed: "Responder failed"
        }
    }

    @MainActor
    private func startResponder() async {
        guard !isWorking else { return }
        isWorking = true
        errorMessage = nil
        profileURL = nil
        defer { isWorking = false }

        do {
            try await server.start()
            status = await server.status()
            let identity = try await server.identity()
            profileURL = try identity.exportStandardConfiguration(brandName: "KagiStore")
        } catch {
            status = await server.status()
            errorMessage = error.localizedDescription
        }
    }
}
