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

    var body: some View {
        List {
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
                    showingPackageOptions = true
                } label: {
                    Label(
                        "Configure tweaks and package options",
                        systemImage: "slider.horizontal.3")
                }
            } footer: {
                Text(
                    "The same Package Options used by Store installs holds selected thin .dylibs, dynamic frameworks, and .deb payloads. Compatibility is checked before signing but cannot be guaranteed; file access is session-scoped, so reselect payloads after relaunch."
                )
            }
        }
        .navigationTitle("Tweaks")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showingPackageOptions) {
            PackageOptionsSheet()
        }
    }
}
