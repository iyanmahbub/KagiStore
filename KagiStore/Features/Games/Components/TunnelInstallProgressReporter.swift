// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreNetwork

/// Bridges an escaping sendable progress callback to an async sequence a SwiftUI view can drain,
/// keeping `@State` mutation on the main actor.
///
/// `AFCTunnelInstaller` reports progress from whichever executor the upload runs on, and a
/// SwiftUI view cannot capture `@State` in an escaping closure. The view subscribes to
/// ``makeStream()`` and applies each state on the main actor instead.
actor TunnelInstallProgressReporter {
    private var latest: AFCTunnelInstallState?
    private var continuations: [UUID: AsyncStream<AFCTunnelInstallState>.Continuation] = [:]

    /// Emits the newest state to every active listener.
    func record(_ state: AFCTunnelInstallState) {
        latest = state
        for continuation in continuations.values {
            continuation.yield(state)
        }
    }

    /// A stream seeded with the most recent state, so a late subscriber is never blank.
    func makeStream() -> AsyncStream<AFCTunnelInstallState> {
        let id = UUID()
        return AsyncStream { continuation in
            // Runs inside the actor, so mutation here is isolated.
            continuations[id] = continuation
            if let latest { continuation.yield(latest) }
            continuation.onTermination = { [weak self] _ in
                guard let self else { return }
                Task { await self.remove(id) }
            }
        }
    }

    private func remove(_ id: UUID) {
        continuations[id] = nil
    }
}
