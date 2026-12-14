// Copyright (c) KagiStore. All rights reserved.

import Foundation

public extension StoredLibraryApp {
    /// Runtime URL for the current archive, preferring its container-relative reference.
    var resolvedArchiveURL: URL? {
        resolveArchiveURL(for: archiveURL) ?? resolveArchiveURL(for: originalArchiveURL)
    }

    /// Runtime URL for the original unsigned archive used by signing and renewal.
    var resolvedOriginalArchiveURL: URL? {
        LibraryArchiveURLResolver.resolve(relativePath: originalArchiveRelativePath)
            ?? LibraryArchiveURLResolver.resolve(originalArchiveURL)
            ?? LibraryArchiveURLResolver.resolve(relativePath: archiveRelativePath)
            ?? LibraryArchiveURLResolver.resolve(archiveURL)
    }

    /// Resolves a stored archive reference, including legacy absolute URLs from older databases.
    func resolveArchiveURL(for storedURL: URL?) -> URL? {
        if let storedURL {
            if storedURL == archiveURL,
               let current = LibraryArchiveURLResolver.resolve(relativePath: archiveRelativePath) {
                return current
            }
            if storedURL == originalArchiveURL,
               let original = LibraryArchiveURLResolver.resolve(relativePath: originalArchiveRelativePath) {
                return original
            }
            return LibraryArchiveURLResolver.resolve(storedURL)
        }
        return LibraryArchiveURLResolver.resolve(relativePath: originalArchiveRelativePath)
            ?? LibraryArchiveURLResolver.resolve(relativePath: archiveRelativePath)
    }
}
