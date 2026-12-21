//
//  JobState.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Lifecycle of a persisted job.
///
/// Jobs move forward along `queued → preparing → running → verifying →
/// completed`. Failures and interruptions remain explicit states. An
/// interruption is not automatically resumable: recovery requires a
/// checkpoint that explicitly marks a safe continuation point.
public enum JobState: String, Codable, Sendable, Hashable, CaseIterable {
    /// Waiting for a worker to pick it up.
    case queued
    /// Preparing inputs: downloads, extraction, staging.
    case preparing
    /// Doing the work.
    case running
    /// Checking the result before declaring success.
    case verifying
    /// Done; the result is delivered.
    case completed
    /// The work threw; may move to retry or cancellation.
    case failed
    /// The process went away mid-run; resumable from a checkpoint.
    case interrupted
    /// Waiting for a retry attempt to be scheduled.
    case retryPending
    /// Stopped on request; no further transitions.
    case cancelled

    /// The forward path a healthy job walks, in order.
    public static let progressPath: [JobState] = [
        .queued, .preparing, .running, .verifying, .completed,
    ]

    /// No further transitions are possible.
    public var isTerminal: Bool {
        self == .completed || self == .cancelled
    }

    /// Whether the job currently occupies work or retry-queue capacity.
    /// Failed and interrupted jobs await explicit policy/recovery and do not
    /// count as active work.
    public var isActive: Bool {
        switch self {
        case .queued, .preparing, .running, .verifying, .retryPending:
            return true
        case .completed, .failed, .interrupted, .cancelled:
            return false
        }
    }

    /// Whether `self → next` is a legal transition.
    public func canTransition(to next: JobState) -> Bool {
        switch (self, next) {
        case (.queued, .preparing), (.queued, .interrupted), (.queued, .cancelled),
            (.preparing, .running), (.preparing, .failed),
            (.preparing, .interrupted), (.preparing, .cancelled),
            (.running, .verifying), (.running, .failed),
            (.running, .interrupted), (.running, .cancelled),
            (.verifying, .completed), (.verifying, .failed),
            (.verifying, .interrupted), (.verifying, .cancelled),
            (.failed, .retryPending), (.failed, .cancelled),
            (.retryPending, .queued), (.retryPending, .interrupted),
            (.retryPending, .cancelled),
            (.interrupted, .queued), (.interrupted, .retryPending),
            (.interrupted, .cancelled):
            return true
        default:
            return false
        }
    }
}
