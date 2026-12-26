//
//  JITToolsView.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
import KagiStoreKit

/// JIT destination: the honest state of a capability this app cannot grant itself.
struct JITToolsView: View {
    /// Filled from what the device reports, and left `nil` when nothing has been
    /// observed — an absence of evidence is not availability.
    var deviceReportsJIT: Bool? = nil

    var body: some View {
        List {
            Section {
                Text(ContainerIsolation.jitDisclosure(deviceReportsJIT: deviceReportsJIT))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Section("What KagiStore will not claim") {
                ForEach(
                    [
                        "That JIT is enabled because a package was signed.",
                        "That a package runs unmodified because a container exists.",
                        "That attach succeeded because a process was found.",
                    ], id: \.self
                ) { claim in
                    Label(claim, systemImage: "xmark.circle")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .labelStyle(.titleOnly)
                }
            }
        }
        .navigationTitle("JIT")
    }
}
