// Copyright (c) KagiStore. All rights reserved.

import Foundation
import SwiftUI

/// First-run walkthrough covering the three setup steps: source, certificate, signed IPA.
struct HomeOnboardingSheet: View {
    let container: AppContainer

    @Environment(\.dismiss) private var dismiss
    @State private var page = 0

    private struct Page: Identifiable {
        let id: Int
        let symbol: String
        let title: String
        let body: String
    }

    private let pages: [Page] = [
        Page(
            id: 0,
            symbol: "square.stack.3d.up.fill",
            title: "Add a source",
            body: "Sources are AltStore-compatible repository JSON feeds. Add one from Discover, "
                + "then pull to refresh the catalog."
        ),
        Page(
            id: 1,
            symbol: "checkmark.seal.fill",
            title: "Import a certificate",
            body: """
            Bring a development or distribution certificate as a .p12 with its
            provisioning profile, or sign in with an Apple ID to provision automatically.
            """
        ),
        Page(
            id: 2,
            symbol: "signature",
            title: "Sign and install",
            body: "Pick an IPA in Library, choose the certificate, "
                + "inject tweaks from Studio, then install over the local HTTPS handoff."
        )
    ]

    var body: some View {
        NavigationStack {
            VStack(spacing: 24) {
                TabView(selection: $page) {
                    ForEach(pages) { item in
                        VStack(spacing: 16) {
                            Image(systemName: item.symbol)
                                .font(.system(size: 56))
                                .foregroundStyle(.tint)
                                .padding(.top, 40)
                            Text(item.title)
                                .font(.title2.bold())
                                .multilineTextAlignment(.center)
                            Text(item.body)
                                .font(.body)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 24)
                            Spacer()
                        }
                        .tag(item.id)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .always))

                Button(page == pages.count - 1 ? "Get started" : "Continue") {
                    if page == pages.count - 1 {
                        UserDefaults.standard.set(true, forKey: "didCompleteOnboarding")
                        dismiss()
                    } else {
                        withAnimation { page += 1 }
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .padding(.horizontal, 24)
                .padding(.bottom, 24)
            }
            .navigationTitle("Welcome to KagiStore")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Skip") { dismiss() }
                }
            }
        }
        .presentationDetents([.large])
    }
}
