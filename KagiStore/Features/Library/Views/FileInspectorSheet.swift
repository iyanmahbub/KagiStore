// Copyright (c) KagiStore. All rights reserved.

import Foundation
import Storage
import SwiftUI
import UIKit

/// Bounded text inspection, safe editing, and streamed checksums for one workspace file.
struct FileInspectorSheet: View {
    let fileURL: URL
    var startsInEditMode = false

    @Environment(\.dismiss) private var dismiss
    @State private var textContent = ""
    @State private var digest: FileDigestRecord?
    @State private var errorMessage: String?
    @State private var isLoading = true
    @State private var isEditing = false
    @State private var isSaving = false

    private var supportsText: Bool {
        ["txt", "log", "json", "plist"].contains(fileURL.pathExtension.lowercased())
    }

    private var isInfoPlist: Bool {
        fileURL.lastPathComponent.caseInsensitiveCompare("Info.plist") == .orderedSame
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    LabeledContent("Name", value: fileURL.lastPathComponent)
                    if let digest {
                        LabeledContent(
                            "Size",
                            value: ByteCountFormatter.string(fromByteCount: digest.byteCount, countStyle: .file)
                        )
                    }
                } header: { Text("File") }
                if supportsText {
                    Section {
                        if isInfoPlist {
                            Text("Edits are saved to this workspace file only; they do not rewrite a separate IPA archive.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        TextEditor(text: $textContent)
                            .font(.system(.footnote, design: .monospaced))
                            .frame(minHeight: 260)
                            .disabled(!isEditing || isLoading)
                        if isEditing {
                            Button("Save Changes", systemImage: "checkmark") {
                                saveText()
                            }
                            .disabled(isSaving)
                        }
                    } header: { Text(isInfoPlist ? "Info.plist XML" : "Contents") }
                }
                Section {
                    if let digest {
                        digestRow(title: "SHA-256", value: digest.sha256)
                        digestRow(title: "MD5", value: digest.md5)
                    } else if isLoading {
                        ProgressView("Calculating digests…")
                    }
                    if let errorMessage {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(.red)
                            .textSelection(.enabled)
                    }
                } header: { Text("Checksums") }
            }
            .navigationTitle(isInfoPlist ? "Edit Info.plist" : "Inspect File")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                if supportsText {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(isEditing ? "Cancel Edit" : "Edit") {
                            isEditing.toggle()
                            if !isEditing { loadFile() }
                        }
                        .disabled(isLoading || isSaving)
                    }
                }
            }
            .task {
                isEditing = startsInEditMode && isInfoPlist
                loadFile()
            }
        }
    }

    private func digestRow(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).font(.caption.weight(.semibold))
                Spacer()
                Button("Copy") { UIPasteboard.general.string = value }
                    .font(.caption)
            }
            Text(value)
                .font(.system(.caption2, design: .monospaced))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func loadFile() {
        isLoading = true
        errorMessage = nil
        Task {
            do {
                let url = fileURL
                let needsText = supportsText
                let result = try await Task.detached(priority: .userInitiated) {
                    let digest = try FileDigestService.digest(at: url)
                    let content = needsText ? try FileTextDocument.readText(at: url) : ""
                    return (digest, content)
                }.value
                digest = result.0
                textContent = result.1
            } catch {
                errorMessage = error.localizedDescription
            }
            isLoading = false
        }
    }

    private func saveText() {
        isSaving = true
        errorMessage = nil
        Task {
            do {
                let url = fileURL
                let updatedText = textContent
                try await Task.detached(priority: .userInitiated) {
                    try FileTextDocument.writeText(updatedText, to: url)
                }.value
                isEditing = false
                loadFile()
            } catch {
                errorMessage = error.localizedDescription
            }
            isSaving = false
        }
    }

}

private enum FileTextDocument {
    static func readText(at url: URL) throws -> String {
        let data = try BoundedFileReader.read(from: url, maximumSize: 4 * 1_024 * 1_024)
        return try readText(
            data,
            pathExtension: url.pathExtension,
            lastPathComponent: url.lastPathComponent
        )
    }

    private static func readText(
        _ data: Data,
        pathExtension: String,
        lastPathComponent: String
    ) throws -> String {
        switch pathExtension.lowercased() {
        case "plist":
            let object = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
            if lastPathComponent.caseInsensitiveCompare("Info.plist") == .orderedSame,
               !(object is [String: Any] || object is NSDictionary) {
                throw CocoaError(.propertyListReadCorrupt)
            }
            let xml = try PropertyListSerialization.data(fromPropertyList: object, format: .xml, options: 0)
            guard let text = String(data: xml, encoding: .utf8) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            return text
        case "json":
            let object = try JSONSerialization.jsonObject(with: data)
            let formatted = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
            guard let text = String(data: formatted, encoding: .utf8) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            return text
        default:
            guard let text = String(data: data, encoding: .utf8) else {
                throw CocoaError(.fileReadInapplicableStringEncoding)
            }
            return text
        }
    }

    static func writeText(_ text: String, to url: URL) throws {
        let data = Data(text.utf8)
        switch url.pathExtension.lowercased() {
        case "json": _ = try JSONSerialization.jsonObject(with: data)
        case "plist":
            let object = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
            if url.lastPathComponent.caseInsensitiveCompare("Info.plist") == .orderedSame,
               !(object is [String: Any] || object is NSDictionary) {
                throw CocoaError(.propertyListWriteInvalid)
            }
        default: break
        }
        try data.write(to: url, options: .atomic)
    }
}
