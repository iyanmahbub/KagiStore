// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import KagiStoreMachO
import Storage
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

/// Detailed Mach-O dependency and loader inspector for a single tweak in the Vault.
struct TweakDetailView: View {
    @Bindable var tweak: StoredTweak
    let container: AppContainer
    @Environment(\.modelContext) private var modelContext
    @State private var liveReport: MachODependencyReport?

    private var dependencyCount: Int {
        liveReport?.linkedLibraries.count ?? tweak.dependencies.count
    }

    var body: some View {
        List {
            Section {
                LabeledContent("Name", value: tweak.name)
                LabeledContent("Type", value: ".\(tweak.kindRaw)")
                if tweak.sizeBytes > 0 {
                    LabeledContent("Size",
                                   value: ByteCountFormatter.string(fromByteCount: tweak.sizeBytes, countStyle: .file))
                }
                Label(
                    dependencyCount == 0 ? "No dynamic dependencies detected" : "\(dependencyCount) dynamic dependencies",
                    systemImage: dependencyCount == 0 ? "checkmark.circle" : "point.3.connected.trianglepath.dotted"
                )
                .font(.footnote)
                .foregroundStyle(dependencyCount == 0 ? Color.secondary : Color.orange)
                Toggle("Enabled by Default", isOn: Binding(
                    get: { tweak.isEnabled },
                    set: { newValue in
                        tweak.isEnabled = newValue
                        try? modelContext.save()
                    }
                ))
            } header: {
                Text("Overview")
            }

            Section {
                let archs = liveReport?.architectures ?? tweak.architectures
                LabeledContent("Architectures",
                               value: archs.isEmpty ? "Universal / Resource" : archs.joined(separator: ", "))
                let needsLoader = liveReport?.requiresSubstrateLoader ?? tweak.requiresSubstrateLoader
                HStack {
                    Label("ElleKit / CydiaSubstrate", systemImage: "cpu.fill")
                    Spacer()
                    Text(needsLoader ? "Auto-Injected" : "Not Required")
                        .font(.subheadline)
                        .foregroundStyle(needsLoader ? Color.purple : Color.secondary)
                }
                if let installName = liveReport?.installName {
                    LabeledContent("Install Name", value: installName)
                        .font(.caption)
                }
            } header: {
                Text("Loader & Architectures")
            }

            let linked = liveReport?.linkedLibraries ?? tweak.dependencies
            Section {
                if linked.isEmpty {
                    Text("No dynamic library load commands detected.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(linked, id: \.self) { dep in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(dep)
                                .font(.caption.monospaced())
                            let rewritten = TweakLibraryService.rewriteJailbreakDylibPath(dep)
                            if rewritten != dep {
                                Text("Rewritten to \(rewritten)")
                                    .font(.caption2)
                                    .foregroundStyle(.tint)
                            }
                        }
                    }
                }
            } header: {
                Text("Mach-O LC_LOAD_DYLIB Dependencies (\(linked.count))")
            }

            if let rpaths = liveReport?.rpaths, !rpaths.isEmpty {
                Section {
                    ForEach(rpaths, id: \.self) { rp in
                        Text(rp).font(.caption.monospaced())
                    }
                } header: {
                    Text("Runpath Search Paths (LC_RPATH)")
                }
            }
        }
        .navigationTitle(tweak.name)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            let item = TweakItem(id: tweak.id, name: tweak.name, fileURL: tweak.fileURL, isEnabled: tweak.isEnabled)
            if let report = try? container.tweakService.inspectDependencies(for: item) {
                liveReport = report
                tweak.architectures = report.architectures
                tweak.dependencies = report.linkedLibraries
                tweak.requiresSubstrateLoader = report.requiresSubstrateLoader
                try? modelContext.save()
            }
        }
    }
}
