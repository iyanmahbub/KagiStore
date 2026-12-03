// Copyright (c) KagiStore. All rights reserved.

import Foundation
import Network
import SwiftUI
import UniformTypeIdentifiers

/// Explains the pairing-file requirement and hosts the system file importer.
struct PairingImportSheet: View {
    let onPick: (Result<[URL], any Error>) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var showingImporter = false

    var body: some View {
        NavigationStack {
            List {
                Section("Accepted formats") {
                    Label("Lockdown pairing record (.plist)", systemImage: "doc.text")
                    Label("iOS Remote Pairing record (.rppairing)", systemImage: "iphone.gen3.badge.key")
                }
                Section {
                    Text("""
                    A pairing record authorizes the \(AFCTunnelInstaller.defaultHost) device tunnel
                    used for silent installation and JIT debugging. It is validated against
                    \(PairingFileValidator.maximumFileSize / 1_024) KiB before import and stored with
                    file protection.
                    """
                    )
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Section {
                    Button {
                        showingImporter = true
                    } label: {
                        Label("Choose pairing file", systemImage: "square.and.arrow.down")
                    }
                }
            }
            .navigationTitle("Import Pairing File")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .fileImporter(
                isPresented: $showingImporter,
                allowedContentTypes: [.data, .propertyList],
                allowsMultipleSelection: false
            ) { result in
                onPick(result)
                dismiss()
            }
        }
        .presentationDetents([.medium, .large])
    }
}
