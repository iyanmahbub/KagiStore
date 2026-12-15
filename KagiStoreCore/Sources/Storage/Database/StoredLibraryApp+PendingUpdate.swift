// Copyright (c) KagiStore. All rights reserved.

import Foundation

extension StoredLibraryApp {
    public var pendingUpdateArchiveURL: URL? {
        get { LibraryArchiveURLResolver.resolve(relativePath: pendingUpdateArchiveRelativePath) }
        set { pendingUpdateArchiveRelativePath = newValue.flatMap { LibraryArchiveURLResolver.relativePath(for: $0) } }
    }

    public var hasPendingUpdate: Bool {
        pendingUpdateArchiveURL != nil && pendingUpdateVersion != nil
    }

    public func clearPendingUpdate() {
        pendingUpdateArchiveRelativePath = nil
        pendingUpdateVersion = nil
        pendingUpdateBuildNumber = nil
        pendingUpdateIdentifier = nil
    }
}
