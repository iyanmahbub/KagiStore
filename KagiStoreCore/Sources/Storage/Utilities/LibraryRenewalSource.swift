// Copyright (c) KagiStore. All rights reserved.

import Foundation

/// The archive a renewal re-signs, and whether it already carries earlier signing output.
public struct LibraryRenewalSource: Equatable, Sendable {
    public let archive: URL
    /// `true` when the pristine source is gone and `archive` is the previous signed output.
    /// Renewing from it must not add clone suffixes or tweaks again, because it already contains them.
    public let isPreviouslySigned: Bool

    public init(archive: URL, isPreviouslySigned: Bool) {
        self.archive = archive
        self.isPreviouslySigned = isPreviouslySigned
    }
}

extension StoredLibraryApp {
    /// Prefers the pristine source archive and falls back to the signed copy once the source was removed,
    /// for example by a cleanup rule or by the user in Files.
    public func renewalSource(
        fileExists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }
    ) -> LibraryRenewalSource? {
        let original = resolvedOriginalArchiveURL ?? originalArchiveURL
        if let original, fileExists(original) {
            return LibraryRenewalSource(archive: original, isPreviouslySigned: false)
        }
        let archive = resolvedArchiveURL ?? archiveURL
        guard let archive, archive != original, fileExists(archive) else { return nil }
        return LibraryRenewalSource(archive: archive, isPreviouslySigned: originKind == "signed")
    }
}
