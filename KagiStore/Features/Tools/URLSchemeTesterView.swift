//
//  URLSchemeTesterView.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import KagiStoreKit
import SwiftUI

/// Try a `kagistore://` link, an HTTPS link, or another app's scheme without
/// leaving the app to find out what it does.
///
/// KagiStore's own links are resolved *here* first — the router is the same one
/// the system calls — so the screen shows which action a link maps to before it
/// is handed to iOS. Anything else is passed through and reported as accepted or
/// refused, which is all iOS will say.
struct URLSchemeTesterView: View {
    @Environment(\.openURL) private var openURL

    @State private var address = "kagistore://"
    @State private var handoffMessage: String?

    private var trimmed: String {
        address.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var candidateURL: URL? {
        guard !trimmed.isEmpty, !trimmed.contains(where: \.isWhitespace),
            let components = URLComponents(string: trimmed),
            let scheme = components.scheme, !scheme.isEmpty
        else { return nil }
        return components.url
    }

    /// What KagiStore's own router makes of the link, when it is ours.
    private var resolvedAction: String? {
        guard let url = candidateURL, url.scheme?.lowercased() == "kagistore" else { return nil }
        guard let action = DeepLinkRouter.action(from: url) else { return "No action — the link is not one KagiStore recognises." }
        return "Resolves to \(String(describing: action))"
    }

    var body: some View {
        Form {
            Section {
                TextField("kagistore://… or app-scheme://…", text: $address)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .accessibilityIdentifier("tools.urlScheme.field")
                if let candidateURL {
                    LabeledContent("Scheme", value: candidateURL.scheme?.lowercased() ?? "Unknown")
                    if let host = candidateURL.host, !host.isEmpty {
                        LabeledContent("Host", value: host)
                    }
                    Text(candidateURL.absoluteString)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            } header: {
                Text("Address")
            } footer: {
                Text("Paste a link from the website, a share sheet or a QR code to see how it resolves before anything opens.")
            }

            if let resolvedAction {
                Section("KagiStore resolution") {
                    Text(resolvedAction)
                        .font(.footnote)
                        .foregroundStyle(resolvedAction.hasPrefix("No action") ? Theme.warning : .secondary)
                        .accessibilityIdentifier("tools.urlScheme.resolution")
                }
            }

            Section {
                Button {
                    guard let candidateURL else { return }
                    openURL(candidateURL) { accepted in
                        handoffMessage =
                            accepted
                            ? "iOS accepted the handoff. The destination app may still decline the link."
                            : "Nothing on this device accepts that scheme."
                    }
                } label: {
                    Label("Open with iOS", systemImage: "arrow.up.right.square")
                }
                .disabled(candidateURL == nil)
                .accessibilityIdentifier("tools.urlScheme.open")

                ForEach(Self.examples, id: \.self) { example in
                    Button(example) { address = example }
                        .font(.caption)
                }
            } header: {
                Text("Hand off")
            } footer: {
                Text(
                    "Only open links you trust. KagiStore hands the address to iOS and never inspects the destination app."
                )
            }

            if let handoffMessage {
                Section {
                    Text(handoffMessage)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("URL Scheme Lab")
        .navigationBarTitleDisplayMode(.inline)
    }

    private static let examples = [
        "kagistore://library",
        "kagistore://refresh",
        "kagistore://source?url=https://example.com/apps.json",
        "kagistore://loopback",
        "kagistore://settings",
    ]
}
