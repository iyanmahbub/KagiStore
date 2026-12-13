// Copyright (c) KagiStore. All rights reserved.

import Foundation

/// Remembers the most recent Anisette snapshot per server so back-to-back operations of one sign-in
/// or one batch share a single machine identity instead of requesting a new one-time password each time.
///
/// A snapshot is only handed out while it is younger than `lifetime` (one-time passwords expire within
/// about a minute) and only to a caller that holds the provisioning record it was produced from or
/// produced, so a reset or replaced record never receives a stale identity.
public actor AnisetteSnapshotCache {
    public typealias Snapshot = (bundle: AnisetteHeaderBundle, record: AnisetteProvisioningRecord)

    public static let shared = AnisetteSnapshotCache()

    private struct Entry {
        let input: AnisetteProvisioningRecord?
        let bundle: AnisetteHeaderBundle
        let record: AnisetteProvisioningRecord
        let storedAt: Date
    }

    private let lifetime: TimeInterval
    private var entries: [String: Entry] = [:]
    private var generating: Set<String> = []
    private var waiters: [String: [CheckedContinuation<Void, Never>]] = [:]

    public init(lifetime: TimeInterval = 25) {
        self.lifetime = max(1, lifetime)
    }

    /// The cached snapshot for `serverURL`, or `nil` when it expired, was invalidated, or belongs to a
    /// different provisioning record than `existingRecord`.
    public func recentSnapshot(
        for serverURL: URL,
        existingRecord: AnisetteProvisioningRecord?,
        now: Date = .now
    ) -> Snapshot? {
        let key = serverURL.absoluteString
        guard let entry = entries[key] else { return nil }
        guard now.timeIntervalSince(entry.storedAt) < lifetime else {
            entries.removeValue(forKey: key)
            return nil
        }
        guard existingRecord == entry.input || existingRecord == entry.record else { return nil }
        return (entry.bundle, entry.record)
    }

    public func store(
        _ snapshot: Snapshot,
        for serverURL: URL,
        existingRecord: AnisetteProvisioningRecord?,
        now: Date = .now
    ) {
        entries[serverURL.absoluteString] = Entry(
            input: existingRecord,
            bundle: snapshot.bundle,
            record: snapshot.record,
            storedAt: now
        )
    }

    /// Takes the turn to generate headers for `serverURL`. A caller that arrives while another one is
    /// generating for the same server waits here instead of fetching a second identity, then finds the
    /// first caller's snapshot with ``recentSnapshot(for:existingRecord:now:)``.
    /// Whoever returns from this call must call ``endGeneration(for:)`` exactly once.
    func beginGeneration(for serverURL: URL) async {
        let key = serverURL.absoluteString
        guard generating.contains(key) else {
            generating.insert(key)
            return
        }
        await withCheckedContinuation { continuation in
            waiters[key, default: []].append(continuation)
        }
    }

    /// Hands the turn to the next waiting caller, or frees it when nobody waits.
    func endGeneration(for serverURL: URL) {
        let key = serverURL.absoluteString
        guard var queue = waiters[key], !queue.isEmpty else {
            generating.remove(key)
            return
        }
        let next = queue.removeFirst()
        waiters[key] = queue.isEmpty ? nil : queue
        next.resume()
    }

    public func invalidate(serverURL: URL) {
        entries.removeValue(forKey: serverURL.absoluteString)
    }

    public func invalidateAll() {
        entries.removeAll()
    }
}

extension AppleIDSigningService {
    /// Drops the cached snapshot when the server or Apple rejected the machine headers, so the next
    /// attempt requests a new identity instead of replaying the rejected one.
    func discardAnisetteSnapshotIfRejected(_ error: any Error, serverURL: URL) async {
        let underlying = (error as? AppleIDPostVerificationError)?.underlying ?? error
        guard let authenticationError = underlying as? AppleIDAuthenticationError,
              authenticationError.shouldFailoverAnisetteServer else { return }
        await AnisetteSnapshotCache.shared.invalidate(serverURL: serverURL)
    }
}
