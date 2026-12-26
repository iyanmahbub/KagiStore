//
//  ContainersView.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
import KagiStoreKit

/// Containers destination: what container isolation can and cannot do here.
///
/// The screen states the limits instead of showing an empty placeholder, so a
/// guest container is never mistaken for an installed app.
struct ContainersView: View {
    var body: some View {
        List {
            Section {
                Text(ContainerIsolation.stateNotice)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Section("What this build does") {
                ForEach(ContainerIsolation.supportedMechanics, id: \.self) { item in
                    Label(item, systemImage: "checkmark.circle")
                        .font(.subheadline)
                }
            }

            Section("What it cannot do") {
                ForEach(ContainerIsolation.limitations, id: \.self) { limitation in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(limitation.title)
                            .font(.subheadline.weight(.medium))
                        Text(limitation.detail)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .navigationTitle("Containers")
    }
}
