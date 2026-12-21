//
//  AboutView.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI

/// Version, update, diagnostics, storage, and reset rows.
struct AboutView: View {
    let updateNotice: String?
    let updateURL: URL?
    let onOpenUpdate: () -> Void
    let onExportDiagnostics: () -> Void
    let onReset: () -> Void

    var body: some View {
        Section("About") {
            LabeledContent(
                "Version",
                value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0")
            LabeledContent(
                "Build",
                value: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1")
            if let updateNotice {
                Button(action: onOpenUpdate) {
                    Label(updateNotice, systemImage: "arrow.down.circle.fill")
                        .font(.subheadline)
                }
                .tint(Theme.accent)
            }
            LabeledContent("Storage used") {
                Text(Self.storageSize())
                    .font(.subheadline)
            }
            Button("Export diagnostics", action: onExportDiagnostics)
            Button("Reset settings", role: .destructive, action: onReset)
        }
    }

    private static func storageSize() -> String {
        let url = AppEnvironment.workspaceDirectory
        let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey]
        guard
            let enumerator = FileManager.default.enumerator(
                at: url, includingPropertiesForKeys: keys)
        else { return "—" }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            let values = try? fileURL.resourceValues(forKeys: Set(keys))
            total += Int64(values?.totalFileAllocatedSize ?? 0)
        }
        return ByteCountFormatter.string(fromByteCount: total, countStyle: .file)
    }
}
