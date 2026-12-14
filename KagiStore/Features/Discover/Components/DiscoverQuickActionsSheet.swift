// Copyright (c) KagiStore. All rights reserved.

import KagiFoundation
import KagiStoreNetwork
import Storage
import SwiftUI

/// Installation paths available from Discover's app acquisition controls.
enum StoreInstallMode: String, CaseIterable, Identifiable, Equatable, Sendable {
    case downloadOnly
    case downloadAndSign
    case downloadSignAndInstall
    case customize

    var id: String { rawValue }

    var title: String {
        switch self {
        case .downloadOnly: "Download Only"
        case .downloadAndSign: "Download & Sign"
        case .downloadSignAndInstall: "Sign & Install"
        case .customize: "Customize"
        }
    }

    var symbol: String {
        switch self {
        case .downloadOnly: "arrow.down.circle"
        case .downloadAndSign: "signature"
        case .downloadSignAndInstall: "arrow.down.app"
        case .customize: "slider.horizontal.3"
        }
    }

    var detail: String {
        switch self {
        case .downloadOnly: "Save the IPA to your Library."
        case .downloadAndSign: "Save it, then continue in the signing workflow."
        case .downloadSignAndInstall: "Save it, then continue to device installation."
        case .customize: "Choose a source or version before continuing."
        }
    }
}

struct DiscoverQuickActionsSheet: View {
    let package: AppPackage
    let isUpdate: Bool
    let onSelect: (StoreInstallMode) -> Void

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(StoreInstallMode.allCases) { mode in
                        Button {
                            onSelect(mode)
                        } label: {
                            Label {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(mode.title)
                                        .font(.body.weight(.semibold))
                                    Text(mode.detail)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            } icon: {
                                Image(systemName: mode.symbol)
                                    .foregroundStyle(.tint)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                } header: {
                    Text("\(isUpdate ? "Update" : "Get") \(package.name)")
                } footer: {
                    Text("Version \(package.version) · \(package.bundleIdentifier)")
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Quick Actions")
            .navigationBarTitleDisplayMode(.inline)
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}
