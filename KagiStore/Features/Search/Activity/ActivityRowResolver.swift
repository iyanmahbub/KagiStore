//
//  ActivityRowResolver.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Resolution of a stable activity UUID into the exact visible history row.
enum ActivityRowTarget: Equatable {
    case download(UUID)
    case signing(UUID)
    case waitingForSigningHistory
    case missing
    case invalid
}

enum ActivityRowResolver {
    static func resolve(
        _ identifier: String?,
        downloadIDs: Set<UUID>,
        signingHistoryIDs: Set<UUID>,
        signingHistoryLoaded: Bool
    ) -> ActivityRowTarget {
        guard let identifier, let id = UUID(uuidString: identifier) else { return .invalid }
        if downloadIDs.contains(id) { return .download(id) }
        if signingHistoryIDs.contains(id) { return .signing(id) }
        return signingHistoryLoaded ? .missing : .waitingForSigningHistory
    }
}
