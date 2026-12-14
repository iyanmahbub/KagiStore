// Copyright (c) KagiStore. All rights reserved.

import Storage
import SwiftUI

/// Compact source selector for alternate repository builds of a game.
struct GameSourcesPickerSheet: View {
    let listing: GroupedAppListing
    let sourceNames: [UUID: String]
    let onSelect: (AppPackage) -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List(listing.apps) { package in
                Button {
                    onSelect(package)
                    dismiss()
                } label: {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(package.sourceID.flatMap { sourceNames[$0] } ?? "Repository")
                                .font(.subheadline.weight(.semibold))
                            Text("Version \(package.version) · \(package.bundleIdentifier)")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if package.id == listing.apps.first?.id {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(.tint)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .navigationTitle(listing.availabilityDescription)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
