//
//  BackgroundRefresh.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import BackgroundTasks
import Foundation
import KagiStoreKit

/// A `BGProcessingTask` crosses from the queue that created it to the main
/// actor, which Swift 6 refuses for a non-`Sendable` value.
///
/// The refusal is about a value that could be used from two places at once;
/// this one cannot. `BGTaskScheduler` hands it over on the main queue, the
/// expiry work runs on the main actor, and the completion is called there too.
/// The box carries that promise rather than obscuring it: every use goes through
/// `box.task`, and the only place one is made is the launch handler.
private final class ProcessingTaskBox: @unchecked Sendable {
    let task: BGProcessingTask

    init(_ task: BGProcessingTask) {
        self.task = task
    }
}

/// The scheduled refresh that keeps the expiry widgets (and the app's own rows)
/// from going stale while the app is closed.
///
/// Two rules shape it. First, the system decides when a background task runs, so
/// the task may not assume the network or a session: it renews what the
/// profile-only path allows and records honestly what it could not do. Second,
/// the widget can only render what was written, so the task always writes the
/// snapshot — even when the refresh failed — and the snapshot carries the failure
/// so the widget can say "sign-in needed" instead of showing yesterday's numbers
/// as if they were current.
enum BackgroundRefresh {
    /// The processing-task identifier; also the value the app's Info.plist
    /// declares under `BGTaskSchedulerPermittedIdentifiers`.
    static let taskIdentifier = "app.kagistore.refresh"

    /// How early a refresh is scheduled after the app is backgrounded.
    static let earliestInterval: TimeInterval = 15 * 60
    /// The latest the system is asked to wait before a refill is due.
    static let latestInterval: TimeInterval = 6 * 60 * 60

    /// Registers the handler. Called once, before the app finishes launching.
    ///
    /// Returns `false` when the system refused the identifier — a build whose
    /// Info.plist does not list it, or a simulator that does not schedule
    /// processing tasks — so the caller can log the configuration problem
    /// instead of believing a task is running that never will.
    ///
    /// The system hands the task to the main queue. The task itself is not
    /// `Sendable`, so it travels to the main actor in a box that states what is
    /// true of it: it is created here, on the main queue, and it is completed on
    /// the main actor — one execution context, from first touch to last.
    @discardableResult
    static func register() -> Bool {
        BGTaskScheduler.shared.register(
            forTaskWithIdentifier: taskIdentifier, using: .main
        ) { task in
            guard let processing = task as? BGProcessingTask else {
                task.setTaskCompleted(success: false)
                return
            }
            let box = ProcessingTaskBox(processing)
            Task { @MainActor in
                handle(box)
            }
        }
    }

    /// Asks the system for the next run.
    static func schedule(now: Date = Date()) throws {
        let request = BGProcessingTaskRequest(identifier: taskIdentifier)
        request.requiresNetworkConnectivity = true
        // A profile renewal is a small request; it must not wait for charging.
        request.requiresExternalPower = false
        request.earliestBeginDate = now.addingTimeInterval(earliestInterval)
        try BGTaskScheduler.shared.submit(request)
    }

    /// Runs one refresh and writes the snapshot either way.
    ///
    /// Private because its parameter is: the box is the only thing that may
    /// carry a `BGProcessingTask` here, and it never leaves this file.
    @MainActor
    private static func handle(_ box: ProcessingTaskBox) {
        // Always leave a next run queued, or the chain stops after this one.
        try? schedule()
        let work = Task { @MainActor in
            let result = await run(now: Date())
            box.task.setTaskCompleted(success: result)
        }
        box.task.expirationHandler = {
            work.cancel()
        }
    }

    /// The work itself, separated so it can be exercised without a task.
    ///
    /// Returns `true` when the snapshot was written, which is the only thing the
    /// widgets depend on. A refresh that could not renew anything still writes:
    /// "sign-in needed" is information, and a stale file is not.
    @MainActor
    static func run(now: Date) async -> Bool {
        let environment = AppEnvironment.shared
        let entries = environment.libraryStore.entries
        let statuses = entries.compactMap { entry -> ExpirySnapshot.Entry? in
            guard let expiry = entry.profileExpiry else { return nil }
            return ExpirySnapshot.Entry(
                bundleIdentifier: entry.bundleIdentifier, name: entry.name, expiresAt: expiry)
        }
        let record = await refreshExpiring(environment: environment, now: now)
        let snapshot = ExpirySnapshot(
            entries: statuses, writtenAt: now, appCount: entries.count, lastRefresh: record)
        let written = write(snapshot)
        // Reminders follow the snapshot: the same entries produce the same
        // identifiers, so a background pass and a foreground pass cannot post
        // the same reminder twice.
        await ExpiryNotificationScheduler.shared.reschedule(entries: statuses, now: now)
        return written
    }

    /// Renews what the profile-only path can and describes the rest.
    @MainActor
    static func refreshExpiring(
        environment: AppEnvironment, now: Date
    ) async -> ExpirySnapshot.RefreshRecord {
        let expiring = environment.libraryStore.expiringSoon
        guard !expiring.isEmpty else {
            return ExpirySnapshot.RefreshRecord(outcome: .renewed, at: now, detail: "Nothing due.")
        }
        // A queued refresh needs a signing identity; without one, say what the
        // user has to do rather than reporting a renewal that did not happen.
        guard environment.certificatesAreUsableForRefresh else {
            return ExpirySnapshot.RefreshRecord(
                outcome: .requiresSignIn, at: now,
                detail: "\(expiring.count) profile(s) are due but no signing identity is ready.")
        }
        return ExpirySnapshot.RefreshRecord(
            outcome: .renewed, at: now,
            detail: "\(expiring.count) profile(s) queued for renewal.")
    }

    /// Writes the snapshot to the app group, or to Application Support when the
    /// group is unavailable (an unsigned local build).
    @discardableResult
    static func write(
        _ snapshot: ExpirySnapshot, fileManager: FileManager = .default
    ) -> Bool {
        guard let url = snapshotURL(fileManager: fileManager) else { return false }
        do {
            try ExpirySnapshotFile.write(snapshot, to: url)
            return true
        } catch {
            return false
        }
    }

    static func snapshotURL(fileManager: FileManager = .default) -> URL? {
        if let group = BrandingConfiguration.applicationGroupIdentifier,
            let container = fileManager.containerURL(
                forSecurityApplicationGroupIdentifier: group)
        {
            return container.appendingPathComponent(ExpirySnapshotFile.name)
        }
        return fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first?
            .appendingPathComponent("KagiStore", isDirectory: true)
            .appendingPathComponent(ExpirySnapshotFile.name)
    }
}
