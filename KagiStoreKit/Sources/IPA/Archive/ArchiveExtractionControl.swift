//
//  ArchiveExtractionControl.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Thread-safe pause and cancellation control for archive extraction and writing.
/// Pause/cancel requests take effect at member boundaries, matching the
/// import UI's progress granularity without interrupting a decoder midway.
public final class ArchiveExtractionControl: @unchecked Sendable {
    private let condition = NSCondition()
    private var paused = false
    private var cancelled = false
    private var waiting = false

    public init() {}

    public var isPaused: Bool {
        condition.lock()
        defer { condition.unlock() }
        return paused && !cancelled
    }

    public var isCancelled: Bool {
        condition.lock()
        defer { condition.unlock() }
        return cancelled
    }

    public var isWaitingForResume: Bool {
        condition.lock()
        defer { condition.unlock() }
        return waiting
    }

    public func pause() {
        condition.lock()
        defer { condition.unlock() }
        guard !cancelled else { return }
        paused = true
    }

    public func resume() {
        condition.lock()
        defer { condition.unlock() }
        paused = false
        condition.broadcast()
    }

    public func cancel() {
        condition.lock()
        defer { condition.unlock() }
        cancelled = true
        paused = false
        condition.broadcast()
    }

    /// Blocks at archive member or chunk boundaries; cancellation wakes a paused pass.
    func waitUntilResumed() throws {
        condition.lock()
        defer { condition.unlock() }
        while paused && !cancelled {
            waiting = true
            condition.wait()
        }
        waiting = false
        if cancelled { throw CancellationError() }
    }
}
