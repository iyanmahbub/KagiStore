// Copyright (c) KagiStore. All rights reserved.

import Foundation
import Signing
import Storage
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Static IPA metadata inspector and two-archive comparison workbench.
struct IPAStudioView: View {
    @State private var reports: [IPAStudioReport] = []
    @State private var diff: IPAStudioDiffReport?
    @State private var isAnalyzing = false
    @State private var showingImporter = false
    @State private var statusMessage: String?

    var body: some View {
        List {
            Section {
                Button {
                    showingImporter = true
                } label: {
                    Label(reports.isEmpty ? "Choose IPA" : "Choose IPA or compare two", systemImage: "doc.zipper")
                }
                .disabled(isAnalyzing)
                if isAnalyzing { ProgressView("Inspecting archive metadata…") }
                Text("Analysis is read-only and performed locally. Choose two archives to compare metadata.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            if reports.count == 2, let diff {
                diffSection(diff)
            }
            ForEach(Array(reports.enumerated()), id: \.offset) { index, report in
                reportSection(report, index: index)
            }
        }
        .navigationTitle("IPA Studio")
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(
            isPresented: $showingImporter,
            allowedContentTypes: [UTType(filenameExtension: "ipa") ?? .zip],
            allowsMultipleSelection: true
        ) { result in
            importArchives(result)
        }
        .alert("IPA Studio", isPresented: Binding(
            get: { statusMessage != nil },
            set: { if !$0 { statusMessage = nil } }
        )) {
            Button("OK", role: .cancel) { statusMessage = nil }
        } message: {
            Text(statusMessage ?? "")
        }
    }

    // This grouped metadata section mirrors the archive report's visible fields.
    // swiftlint:disable:next function_body_length
    private func reportSection(_ report: IPAStudioReport, index: Int) -> some View {
        Section {
            if let imageData = report.appIconData, let image = UIImage(data: imageData) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 84, height: 84)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .accessibilityLabel("Application icon preview")
            }
            if let iconPath = report.appIconPath {
                LabeledContent("Icon file", value: URL(fileURLWithPath: iconPath).lastPathComponent)
            }
            LabeledContent("Bundle ID", value: report.bundleIdentifier)
            LabeledContent("Name", value: report.displayName)
            LabeledContent("Version", value: report.version)
            LabeledContent("Minimum OS", value: report.minimumOSVersion ?? "Not declared")
            LabeledContent("Architectures", value: report.architectures.joined(separator: ", "))
            LabeledContent(
                "URL schemes",
                value: report.urlSchemes.isEmpty ? "None" : report.urlSchemes.joined(separator: ", ")
            )
            LabeledContent("Extensions", value: "\(report.extensionBundleIdentifiers.count)")
            LabeledContent("Linked libraries", value: "\(report.linkedLibraries.count)")
            LabeledContent("Encrypted slices", value: "\(report.encryptedSliceCount)")
            LabeledContent("IPA archive", value: formattedBytes(report.sizeBreakdown.ipaBytes))
            LabeledContent("App bundle", value: formattedBytes(report.sizeBreakdown.appBundleBytes))
            LabeledContent("Executable", value: formattedBytes(report.sizeBreakdown.executableBytes))
            LabeledContent("Frameworks", value: formattedBytes(report.sizeBreakdown.frameworkBytes))
            LabeledContent("Watch apps", value: formattedBytes(report.sizeBreakdown.watchAppBytes))
            LabeledContent("Localizations", value: formattedBytes(report.sizeBreakdown.localizationBytes))
            LabeledContent("Assets", value: formattedBytes(report.sizeBreakdown.assetBytes))
            LabeledContent("Other app files", value: formattedBytes(report.sizeBreakdown.otherBytes))
            if !report.buildMetadata.isEmpty {
                ForEach(Array(report.buildMetadata.enumerated()), id: \.offset) { _, metadata in
                    LabeledContent(
                        "\(metadata.architecture) · \(metadata.platform)",
                        value: "Minimum \(metadata.minimumOSVersion), SDK \(metadata.sdkVersion ?? "Unknown")"
                    )
                }
            }
            if !report.extensionBundleIdentifiers.isEmpty {
                LabeledContent("Extension IDs", value: report.extensionBundleIdentifiers.joined(separator: ", "))
            }
            if report.profileExpirationDate != nil || !report.profileEntitlements.isEmpty {
                LabeledContent("Profile devices", value: "\(report.profileDeviceCount)")
                if let expirationDate = report.profileExpirationDate {
                    LabeledContent(
                        "Profile expires",
                        value: expirationDate.formatted(date: .abbreviated, time: .shortened)
                    )
                }
                LabeledContent("Profile entitlements", value: "\(report.profileEntitlements.count)")
            }
            if !report.profileAppGroups.isEmpty {
                LabeledContent("Profile App Groups", value: report.profileAppGroups.joined(separator: ", "))
            }
        } header: { Text(index == 0 ? "Archive A · \(report.fileName)" : "Archive B · \(report.fileName)") }
    }

    private func diffSection(_ diff: IPAStudioDiffReport) -> some View {
        Section {
            LabeledContent("Archive size delta", value: signedByteCount(diff.archiveSizeDelta))
            if diff.changes.isEmpty {
                Text("No metadata differences were found.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(diff.changes) { change in
                    VStack(alignment: .leading, spacing: 3) {
                        Text("\(change.kind.rawValue.capitalized) · \(change.category.rawValue)")
                            .font(.subheadline.weight(.medium))
                        Text(change.key).font(.caption.monospaced())
                        if let oldValue = change.oldValue, let newValue = change.newValue {
                            Text("\(oldValue) → \(newValue)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else if let value = change.newValue ?? change.oldValue {
                            Text(value).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        } header: { Text("Comparison · \(diff.changes.count) changes") }
    }

    private func formattedBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private func signedByteCount(_ bytes: Int64) -> String {
        let magnitude = bytes == Int64.min ? Int64.max : (bytes < 0 ? -bytes : bytes)
        let value = ByteCountFormatter.string(fromByteCount: magnitude, countStyle: .file)
        return bytes > 0 ? "+\(value)" : bytes < 0 ? "−\(value)" : value
    }

    private func importArchives(_ result: Result<[URL], any Error>) {
        guard case .success(let urls) = result else {
            if case .failure(let error) = result { statusMessage = error.localizedDescription }
            return
        }
        guard (1...2).contains(urls.count) else {
            statusMessage = "Choose one or two IPA archives."
            return
        }
        isAnalyzing = true
        Task {
            defer { isAnalyzing = false }
            do {
                var analyzed: [IPAStudioReport] = []
                let analyzer = IPAStudioAnalyzer()
                for url in urls {
                    let staged = try SecurityScopedFileCopier.copy(
                        from: url,
                        to: try SecurityScopedFileCopier.applicationSupportDirectory(),
                        preferredName: url.lastPathComponent,
                        maximumSize: 512 * 1_024 * 1_024
                    )
                    defer { try? FileManager.default.removeItem(at: staged) }
                    let data = try BoundedFileReader.read(from: staged, maximumSize: 512 * 1_024 * 1_024)
                    analyzed.append(try await Task.detached(priority: .userInitiated) {
                        try analyzer.analyze(data: data, fileName: url.lastPathComponent)
                    }.value)
                }
                reports = analyzed
                diff = analyzed.count == 2
                    ? IPAStudioDiffer.compare(analyzed[0], analyzed[1])
                    : nil
            } catch {
                reports = []
                diff = nil
                statusMessage = error.localizedDescription
            }
        }
    }
}
