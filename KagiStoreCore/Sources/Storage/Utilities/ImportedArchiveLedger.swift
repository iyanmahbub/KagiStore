// Copyright (c) KagiStore. All rights reserved.

import Foundation

/// Remembers which archive files the import rules have already looked at.
///
/// A file can stay on disk after its Library entry is deleted, and the Library may pick it up again
/// later. Without this record, Auto Sign would sign the same file every time that happens, and
/// switching Auto Sign on would sign files that were imported long before.
public struct ImportedArchiveLedger {
    public static let defaultsKey = "signingRules.handledArchives"
    public static let defaultLimit = 500

    private let defaults: UserDefaults
    private let limit: Int

    public init(defaults: UserDefaults = .standard, limit: Int = ImportedArchiveLedger.defaultLimit) {
        self.defaults = defaults
        self.limit = max(1, limit)
    }

    /// Records the archive and returns `true` only the first time it is seen.
    public func claim(_ archive: URL) -> Bool {
        let identifier = archive.standardizedFileURL.path
        var entries = defaults.stringArray(forKey: Self.defaultsKey) ?? []
        guard !entries.contains(identifier) else { return false }
        entries.append(identifier)
        if entries.count > limit {
            entries.removeFirst(entries.count - limit)
        }
        defaults.set(entries, forKey: Self.defaultsKey)
        return true
    }

    public func contains(_ archive: URL) -> Bool {
        (defaults.stringArray(forKey: Self.defaultsKey) ?? []).contains(archive.standardizedFileURL.path)
    }
}
