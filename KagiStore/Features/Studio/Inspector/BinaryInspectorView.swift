// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import KagiStoreArchives
import KagiStoreMachO
import Signing
import Storage
import SwiftUI
import UniformTypeIdentifiers

/// FairPlay and dependency inspection for one imported IPA, app bundle, or dylib.
struct BinaryInspectorView: View {
    let container: AppContainer

    @State private var report: FairPlayInspector.Report?
    @State private var machOReport: MachODependencyReport?
    @State private var archiveAudit: SignedArchiveAuditor.Report?
    @State private var fileName: String?
    @State private var showingImporter = false
    @State private var statusMessage: String?
    @State private var isInspecting = false

    var body: some View {
        List {
            Section {
                Button {
                    showingImporter = true
                } label: {
                    Label("Choose binary or IPA", systemImage: "doc.badge.gearshape")
                }
                .disabled(isInspecting)
                if isInspecting { ProgressView() }
            }

            if let report {
                Section {
                    LabeledContent("Slices", value: "\(report.slices.count)")
                    LabeledContent("Encrypted", value: "\(report.encryptedCount)")
                    LabeledContent("Status", value: report.isFairPlayEncrypted ? "FairPlay-encrypted" : "Decrypted")
                    ForEach(report.slices) { slice in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(slice.architecture).font(.subheadline.weight(.medium))
                            Text(slice.isEncrypted ? "cryptid \(slice.cryptID) · encrypted" : "cryptid 0 · decrypted")
                                .font(.caption)
                                .foregroundStyle(slice.isEncrypted ? Color.orange : Color.secondary)
                        }
                    }
                } header: { Text("Encryption") }
            }

            if let archiveAudit {
                archiveAuditSection(archiveAudit)
            }

            if let machOReport {
                Section {
                    if machOReport.linkedLibraries.isEmpty {
                        Text("No dynamic libraries are linked.").font(.footnote).foregroundStyle(.secondary)
                    } else {
                        ForEach(machOReport.linkedLibraries, id: \.self) { dylib in
                            Text(dylib).font(.system(.caption, design: .monospaced))
                        }
                    }
                    if machOReport.requiresSubstrateLoader {
                        Label("Links CydiaSubstrate", systemImage: "exclamationmark.triangle")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                } header: { Text("Dependencies") }
            }

            if fileName == nil {
                Section {
                    ContentUnavailableView(
                        "Inspect a binary",
                        systemImage: "cpu",
                        description: Text(
                            "Choose an IPA, .app bundle, or .dylib to review FairPlay status, "
                                + "archive signing material, and linked libraries."
                        )
                    )
                }
            }
        }
        .navigationTitle("Binary Inspector")
        .fileImporter(
            isPresented: $showingImporter,
            allowedContentTypes: [
                .data,
                .archive,
                .folder,
                UTType(filenameExtension: "ipa") ?? .data,
                UTType(filenameExtension: "app") ?? .folder
            ],
            allowsMultipleSelection: false
        ) { result in
            Task { await inspect(result) }
        }
        .alert("Binary Inspector", isPresented: Binding(
            get: { statusMessage != nil },
            set: { if !$0 { statusMessage = nil } }
        )) {
            Button("OK", role: .cancel) { statusMessage = nil }
        } message: {
            Text(statusMessage ?? "")
        }
    }

    private func archiveAuditSection(_ audit: SignedArchiveAuditor.Report) -> some View {
        Section {
            LabeledContent("Bundle ID", value: audit.bundleIdentifier)
                .textSelection(.enabled)
            LabeledContent("Provisioning profile", value: audit.hasProvisioningProfile ? "Present" : "Missing")
            LabeledContent("Code signature resources", value: audit.hasCodeResources ? "Present" : "Missing")
            LabeledContent("Install readiness", value: audit.isInstallReady ? "Ready" : "Review findings")
            if let expiration = audit.profileExpirationDate {
                LabeledContent("Profile expires", value: expiration.formatted(date: .abbreviated, time: .omitted))
            }
            ForEach(audit.findings) { finding in
                Label(finding.message, systemImage: finding.severity == .error
                    ? "exclamationmark.triangle.fill"
                    : "info.circle")
                    .font(.caption)
                    .foregroundStyle(finding.severity == .error ? Color.red : Color.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } header: { Text("IPA Archive Audit") }
    }

    private func inspect(_ result: Result<[URL], any Error>) async {
        guard case .success(let urls) = result, let url = urls.first else {
            if case .failure(let error) = result { statusMessage = error.localizedDescription }
            return
        }
        report = nil
        machOReport = nil
        archiveAudit = nil
        fileName = nil
        statusMessage = nil
        isInspecting = true
        defer { isInspecting = false }
        do {
            let output = try await Task.detached(priority: .userInitiated) {
                let staged = try SecurityScopedFileCopier.copy(
                    from: url,
                    to: try SecurityScopedFileCopier.applicationSupportDirectory(),
                    preferredName: url.lastPathComponent,
                    maximumSize: BinaryInspectionLoader.maximumBinarySize
                )
                defer { try? FileManager.default.removeItem(at: staged) }
                return try BinaryInspectionLoader.inspect(staged)
            }.value
            report = output.fairPlayReport
            machOReport = output.dependencyReport
            archiveAudit = output.archiveAudit
            fileName = output.fileName
        } catch {
            statusMessage = error.localizedDescription
        }
    }
}

private struct BinaryInspectionOutput: Sendable {
    let fileName: String
    let fairPlayReport: FairPlayInspector.Report?
    let dependencyReport: MachODependencyReport?
    let archiveAudit: SignedArchiveAuditor.Report?
}

private enum BinaryInspectionLoader {
    static func inspect(_ url: URL) throws -> BinaryInspectionOutput {
        let fileName = url.lastPathComponent
        if url.pathExtension.lowercased() == "ipa" {
            return try inspectArchive(url, fileName: fileName)
        }
        let isDirectory = url.hasDirectoryPath
            || url.pathExtension.lowercased() == "app"
            || (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        let executableData: Data
        if isDirectory {
            executableData = try readExecutableData(inAppBundle: url)
        } else {
            executableData = try BoundedFileReader.read(from: url, maximumSize: maximumBinarySize)
        }
        return try buildOutput(executableData, fileName: fileName, archiveAudit: nil)
    }

    fileprivate static let maximumBinarySize: Int64 = 512 * 1_024 * 1_024

    private static func inspectArchive(_ url: URL, fileName: String) throws -> BinaryInspectionOutput {
        let archiveData = try BoundedFileReader.read(from: url, maximumSize: maximumBinarySize)
        let audit = try SignedArchiveAuditor().audit(data: archiveData, includeMainExecutable: true)
        guard let executableData = audit.mainExecutableData else {
            throw KagiError.invalidInput("The IPA did not contain a readable main executable.")
        }
        return try buildOutput(executableData, fileName: fileName, archiveAudit: audit)
    }

    private static func readExecutableData(inAppBundle url: URL) throws -> Data {
        let infoURL = url.appendingPathComponent("Info.plist")
        let infoData = try BoundedFileReader.read(from: infoURL, maximumSize: 4 * 1_024 * 1_024)
        guard let info = try? PropertyListSerialization.propertyList(
            from: infoData,
            options: [],
            format: nil
        ) as? [String: Any],
              let executable = info["CFBundleExecutable"] as? String,
              !executable.isEmpty,
              !executable.contains("/"),
              !executable.contains("\\") else {
            throw KagiError.invalidInput("The selected app bundle has no safe CFBundleExecutable value.")
        }
        return try BoundedFileReader.read(
            from: url.appendingPathComponent(executable),
            maximumSize: maximumBinarySize
        )
    }

    private static func buildOutput(
        _ data: Data,
        fileName: String,
        archiveAudit: SignedArchiveAuditor.Report?
    ) throws -> BinaryInspectionOutput {
        let fairPlayReport = try? FairPlayInspector().inspect(data: data)
        let dependencyReport = try? TweakDependencyInspector().inspect(machOData: data)
        guard fairPlayReport != nil || dependencyReport != nil || archiveAudit != nil else {
            throw KagiError.invalidInput("The selected file does not contain an inspectable Mach-O binary.")
        }
        return BinaryInspectionOutput(
            fileName: fileName,
            fairPlayReport: fairPlayReport,
            dependencyReport: dependencyReport,
            archiveAudit: archiveAudit
        )
    }
}
