// Copyright (c) KagiStore. All rights reserved.

import Foundation
import SwiftUI

/// A safe handoff surface for testing HTTP links and installed app URL schemes.
struct URLSchemeTesterView: View {
    @Environment(\.openURL) private var openURL
    @State private var address = "https://"
    @State private var statusMessage: String?

    private var candidateURL: URL? {
        let value = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.contains(where: \.isWhitespace),
              let components = URLComponents(string: value),
              let scheme = components.scheme,
              !scheme.isEmpty,
              let url = components.url else { return nil }
        return url
    }

    var body: some View {
        Form {
            Section {
                TextField("https:// or app-scheme://", text: $address)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .accessibilityLabel("URL or app scheme to test")
                if let candidateURL {
                    LabeledContent("Scheme", value: candidateURL.scheme?.lowercased() ?? "Unknown")
                    Text(candidateURL.absoluteString)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            } header: { Text("Target Address") }

            Section {
                Button {
                    guard let candidateURL else { return }
                    openURL(candidateURL) { accepted in
                        statusMessage = accepted
                            ? "iOS accepted the URL handoff. The destination app may still reject it."
                            : "No app accepted this URL scheme."
                    }
                } label: {
                    Label("Open URL", systemImage: "arrow.up.right.square")
                }
                .disabled(candidateURL == nil)

                if let statusMessage {
                    Text(statusMessage)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("Open in iOS")
            } footer: {
                Text(
                    "Only open links and app schemes you trust. This tool passes the address to iOS; "
                        + "it does not inspect the destination app."
                )
            }
        }
        .navigationTitle("URL Scheme Lab")
        .navigationBarTitleDisplayMode(.inline)
    }
}
