//
//  LoopbackResponderSection.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import KagiStoreKit
import SwiftUI

/// Settings › Local loopback tunnel.
///
/// One toggle for a real socket, the two profile files a tunnel client needs, and
/// the responder's own status text — including the port conflict case, which is
/// the only failure a user can clear themselves.
struct LoopbackResponderSection: View {
    @StateObject private var model = LoopbackResponderModel()

    private var statusColor: Color {
        switch model.status {
        case .listening: return .green
        case .portInUse: return .orange
        case .failed: return Theme.danger
        case .starting, .stopped: return .secondary
        }
    }

    var body: some View {
        Section {
            Toggle(
                "Run local loopback responder",
                isOn: Binding(
                    get: { model.isEnabled },
                    set: { enabled in Task { await model.setEnabled(enabled) } }
                )
            )
            .disabled(model.isBusy)
            .accessibilityIdentifier("settings.loopback.responderToggle")

            Label(model.status.message, systemImage: model.status.isRunning ? "dot.radiowaves.left.and.right" : "pause.circle")
                .font(.footnote)
                .foregroundStyle(statusColor)
                .accessibilityIdentifier("settings.loopback.status")

            Button {
                Task { await model.exportStandardProfile() }
            } label: {
                Label("Generate \(model.brandName)-Loopback.conf", systemImage: "square.and.arrow.up")
            }
            if let standardProfileURL = model.standardProfileURL {
                ShareLink(item: standardProfileURL) {
                    Label("Share standard profile", systemImage: "paperplane")
                }
            }

            Button {
                model.exportYAMLProfile()
            } label: {
                Label("Generate \(model.brandName)-Loopback.yaml", systemImage: "square.and.arrow.up")
            }
            if let yamlProfileURL = model.yamlProfileURL {
                ShareLink(item: yamlProfileURL) {
                    Label("Share YAML profile", systemImage: "paperplane")
                }
            }
            if let guide = PublishedGuides.loopbackURL {
                Link(destination: guide) {
                    Label("How each route is configured", systemImage: "book")
                }
                .accessibilityIdentifier("settings.loopback.guide")
            }
        } header: {
            Text("Local UDP responder")
        } footer: {
            Text(
                "The responder answers a local Noise_IK handshake on 127.0.0.1:\(LoopbackTunnelServer.port) and reflects permitted IPv4 packets to this device. It does not forward traffic to another iPhone or provide RemotePairing/RSD. Keep KagiStore in the foreground while a local client uses it — iOS may suspend the listener in the background. If UDP port \(LoopbackTunnelServer.port) is already taken, stop the other local listener first."
            )
        }
        .task {
            await model.loadBrandName()
            await model.refresh()
        }
    }
}
