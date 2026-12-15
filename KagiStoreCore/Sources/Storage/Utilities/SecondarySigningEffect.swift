// Copyright (c) KagiStore. All rights reserved.

import Foundation

/// Runs nonessential persistence after a successful signing/install without changing primary success.
public enum SecondarySigningEffect {
    public static func perform(
        _ operation: @Sendable () async throws -> Void,
        onFailure: @Sendable (any Error) async -> Void
    ) async {
        do {
            try await operation()
        } catch {
            await onFailure(error)
        }
    }
}
