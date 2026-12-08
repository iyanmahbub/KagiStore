// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import KagiStoreMachO
import Storage
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

struct TweakVaultRow: View {
    @Bindable var tweak: StoredTweak
    let container: AppContainer
    @Environment(\.modelContext) private var modelContext

    var body: some View {
        HStack(spacing: 12) {
            NavigationLink {
                TweakDetailView(tweak: tweak, container: container)
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(tweak.name)
                        .font(.headline)
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        Text(".\(tweak.kindRaw.uppercased())")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(.tint.opacity(0.14), in: Capsule())
                            .foregroundStyle(.tint)
                        if tweak.requiresSubstrateLoader {
                            Text("ElleKit")
                                .font(.caption2.weight(.medium))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(.purple.opacity(0.14), in: Capsule())
                                .foregroundStyle(.purple)
                        }
                        if tweak.sizeBytes > 0 {
                            Text(ByteCountFormatter.string(fromByteCount: tweak.sizeBytes, countStyle: .file))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            Spacer()
            Toggle("", isOn: Binding(
                get: { tweak.isEnabled },
                set: { newValue in
                    tweak.isEnabled = newValue
                    try? modelContext.save()
                }
            ))
            .labelsHidden()
        }
    }
}
