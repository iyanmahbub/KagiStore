// Copyright (c) KagiStore. All rights reserved.

import CryptoKit
import Foundation

/// Metadata for one validated JavaScript script retained in local app storage.
public struct JITScriptRecord: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let fileName: String
    public let sha256: String
    public let byteCount: Int

    public init(id: String, fileName: String, sha256: String, byteCount: Int) {
        self.id = id
        self.fileName = fileName
        self.sha256 = sha256
        self.byteCount = byteCount
    }
}

/// Actor-isolated importer and per-app assignment registry for local JIT scripts.
public actor JITScriptStore {
    public enum ScriptError: LocalizedError, Equatable {
        case invalidExtension
        case invalidFileName
        case emptyOrInvalidUTF8
        case fileTooLarge
        case missingScript
        case digestMismatch

        public var errorDescription: String? {
            switch self {
            case .invalidExtension: "Choose a local file with the .js extension."
            case .invalidFileName: "The JavaScript filename must not contain a path."
            case .emptyOrInvalidUTF8: "The JavaScript file must contain non-empty UTF-8 text."
            case .fileTooLarge: "The JavaScript file exceeds the 12 KiB launch handoff limit."
            case .missingScript: "Select a saved JIT script and a valid app bundle identifier."
            case .digestMismatch: "The saved JIT script failed its SHA-256 integrity check."
            }
        }
    }

    public static let maximumScriptBytes = 12 * 1_024
    private let directory: URL
    private let recordsURL: URL
    private var scripts: [String: JITScriptRecord]
    private var assignments: [String: String]

    public init(directory: URL) throws {
        self.directory = directory
        recordsURL = directory.appendingPathComponent("jit-scripts.json")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if let data = try? Data(contentsOf: recordsURL),
           let state = try? JSONDecoder().decode(PersistedState.self, from: data) {
            scripts = state.scripts
            assignments = state.assignments
        } else {
            scripts = [:]
            assignments = [:]
        }
    }

    @discardableResult
    public func importScript(data: Data, fileName: String) throws -> JITScriptRecord {
        guard !fileName.isEmpty,
              fileName != ".", fileName != "..",
              !fileName.contains("/"), !fileName.contains("\\"),
              !fileName.unicodeScalars.contains(where: { $0.value == 0 }) else {
            throw ScriptError.invalidFileName
        }
        guard URL(fileURLWithPath: fileName).pathExtension.lowercased() == "js" else {
            throw ScriptError.invalidExtension
        }
        guard data.count <= Self.maximumScriptBytes else { throw ScriptError.fileTooLarge }
        guard let source = String(data: data, encoding: .utf8),
              !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ScriptError.emptyOrInvalidUTF8
        }
        let digest = Self.sha256(data)
        let id = String(digest.prefix(24))
        let safeName = URL(fileURLWithPath: fileName).lastPathComponent
        let storedName = "\(id)-\(safeName)"
        let url = directory.appendingPathComponent(storedName)
        try data.write(to: url, options: .atomic)
        let record = JITScriptRecord(id: id, fileName: safeName, sha256: digest, byteCount: data.count)
        scripts[id] = record
        try persist()
        return record
    }

    public func assign(scriptID: String?, to bundleIdentifier: String) throws {
        let bundle = Self.normalizedBundleIdentifier(bundleIdentifier)
        guard !bundle.isEmpty else { throw ScriptError.missingScript }
        if let scriptID {
            guard scripts[scriptID] != nil else { throw ScriptError.missingScript }
            assignments[bundle] = scriptID
        } else {
            assignments.removeValue(forKey: bundle)
        }
        try persist()
    }

    public func assignedScript(for bundleIdentifier: String) throws -> (record: JITScriptRecord, source: String)? {
        let bundle = Self.normalizedBundleIdentifier(bundleIdentifier)
        guard let id = assignments[bundle], let record = scripts[id] else { return nil }
        let url = directory.appendingPathComponent("\(record.id)-\(record.fileName)")
        guard let data = try? Data(contentsOf: url) else { throw ScriptError.missingScript }
        guard Self.sha256(data) == record.sha256,
              let source = String(data: data, encoding: .utf8),
              !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ScriptError.digestMismatch
        }
        return (record, source)
    }

    public func allScripts() -> [JITScriptRecord] {
        scripts.values.sorted { $0.fileName.localizedStandardCompare($1.fileName) == .orderedAscending }
    }

    private func persist() throws {
        let state = PersistedState(scripts: scripts, assignments: assignments)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(state).write(to: recordsURL, options: .atomic)
    }

    private static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func normalizedBundleIdentifier(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private struct PersistedState: Codable {
        let scripts: [String: JITScriptRecord]
        let assignments: [String: String]
    }
}
