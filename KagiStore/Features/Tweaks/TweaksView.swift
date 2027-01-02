//
//  TweaksView.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
import KagiStoreKit

/// Entry point for the existing install-time tweak injection workflow.
/// Payloads and options are owned by PackageOptionsStore and consumed by
/// the normal install/signing pipeline; this view does not create a second injector.
struct TweaksView: View {
    @EnvironmentObject private var packageOptionsStore: PackageOptionsStore
    @State private var showingPackageOptions = false
    @State private var showingRecovery = false

    var body: some View {
        List {
            PersistentTweakVaultSection()
            Section {
                Label {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(
                            packageOptionsStore.injections.isEmpty
                                ? "No tweak payloads selected"
                                : "\(packageOptionsStore.injections.count) payload(s) selected"
                        )
                        .font(.headline)
                        Text("Tweak injection is applied to the next supported install before signing.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: "shippingbox")
                        .foregroundStyle(Theme.accent)
                }
            }

            if !packageOptionsStore.injections.isEmpty {
                Section("Selected payloads") {
                    ForEach(packageOptionsStore.injections, id: \.self) { url in
                        Label(url.lastPathComponent, systemImage: "doc.zipper")
                            .lineLimit(1)
                    }
                }
            }

            Section {
                Button {
                    showingRecovery = true
                } label: {
                    Label("Recover tweaks from a package", systemImage: "arrow.down.doc")
                }
            } footer: {
                Text(
                    "A signed IPA that already ships a tweak, framework or extension can hand those payloads back, so a re-signed build keeps the behaviour it had."
                )
            }

            Section {
                Button {
                    showingPackageOptions = true
                } label: {
                    Label(
                        "Configure tweaks and package options",
                        systemImage: "slider.horizontal.3")
                }
            } footer: {
                Text(
                    "The Per-app Tweak Vault stores .dylib, .deb, dynamic .framework, resource .bundle and host-compatible .appex payloads across launches, assigns them to an exact bundle identifier, and verifies their SHA-256 digest before signing. Each embedded .appex must have a bundle identifier under the selected app and its own matching profile."
                )
            }
        }
        .navigationTitle("Tweaks")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showingPackageOptions) {
            PackageOptionsSheet()
                .kagiEnvironment()
        }
        .sheet(isPresented: $showingRecovery) {
            TweakRecoverySheet()
                .kagiEnvironment()
        }
    }
}
