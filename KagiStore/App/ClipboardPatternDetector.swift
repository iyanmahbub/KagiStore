// Copyright (c) KagiStore. All rights reserved.

import UIKit

/// Isolates UIKit's background pasteboard completion from the caller's actor-isolated state.
enum ClipboardPatternDetector {
    @MainActor
    static func detectProbableWebURL(in pasteboard: UIPasteboard) async -> Bool {
        await withCheckedContinuation { continuation in
            pasteboard.detectPatterns(
                for: [.probableWebURL],
                completionHandler: ClipboardPatternCompletion.make(continuation)
            )
        }
    }
}

private enum ClipboardPatternCompletion {
    static func make(
        _ continuation: CheckedContinuation<Bool, Never>
    ) -> @Sendable (Result<Set<UIPasteboard.DetectionPattern>, any Error>) -> Void {
        { result in
            continuation.resume(returning: (try? result.get().contains(.probableWebURL)) ?? false)
        }
    }
}
