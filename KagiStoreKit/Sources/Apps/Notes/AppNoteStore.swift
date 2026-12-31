//
//  AppNoteStore.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// The private notes a person keeps about their own apps.
///
/// A sideloaded app's working state is rarely obvious from its name: which Apple
/// ID signed it, which tweak it needs, why it was re-signed last week. The note is
/// the place for that, and it never leaves the device — the store writes one JSON
/// file inside the app's own storage and ships nothing.
public actor AppNoteStore {
    /// The most characters one note may hold. Long enough for a paragraph of
    /// detail, short enough that the file cannot become a document store.
    public static let maximumLength = 2_000

    private let fileURL: URL
    private var notes: [String: String]

    /// - Parameter fileURL: where the index lives. Tests pass a temporary file;
    ///   the app passes the workspace's own notes file.
    public init(fileURL: URL) {
        self.fileURL = fileURL
        self.notes = [:]
    }

    /// Reads the stored notes. Safe to call repeatedly; the first call loads.
    @discardableResult
    public func load() -> [String: String] {
        guard notes.isEmpty, let data = try? Data(contentsOf: fileURL),
            let decoded = try? JSONDecoder().decode([String: String].self, from: data)
        else { return notes }
        notes = decoded
        return notes
    }

    /// The note for one app, or an empty string.
    public func note(for bundleIdentifier: String) -> String {
        load()[bundleIdentifier] ?? ""
    }

    /// Every note, for the library's row indicators.
    public func allNotes() -> [String: String] {
        load()
    }

    /// Saves a note, or removes it when the text is blank.
    ///
    /// - Returns: the text actually stored, which is the trimmed input clipped to
    ///   `maximumLength` — so a caller's editor can show what was kept rather than
    ///   assuming it kept everything.
    @discardableResult
    public func setNote(_ text: String, for bundleIdentifier: String) throws -> String {
        guard !bundleIdentifier.isEmpty else { return "" }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let stored =
            trimmed.count > Self.maximumLength
            ? String(trimmed.prefix(Self.maximumLength)) : trimmed
        var current = load()
        if stored.isEmpty {
            current.removeValue(forKey: bundleIdentifier)
        } else {
            current[bundleIdentifier] = stored
        }
        try persist(current)
        notes = current
        return stored
    }

    /// Removes a note.
    public func removeNote(for bundleIdentifier: String) throws {
        var current = load()
        guard current.removeValue(forKey: bundleIdentifier) != nil else { return }
        try persist(current)
        notes = current
    }

    /// Drops notes for apps that are no longer in the library.
    @discardableResult
    public func prune(keeping bundleIdentifiers: Set<String>) throws -> Int {
        let current = load()
        let removed = current.keys.filter { !bundleIdentifiers.contains($0) }
        guard !removed.isEmpty else { return 0 }
        let kept = current.filter { bundleIdentifiers.contains($0.key) }
        try persist(kept)
        notes = kept
        return removed.count
    }

    private func persist(_ notes: [String: String]) throws {
        let directory = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(notes).write(to: fileURL, options: [.atomic, .completeFileProtection])
    }
}
