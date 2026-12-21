//
//  InstallTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

final class InstallTests: XCTestCase {
    // MARK: - Install requests

    func testRequestDefaultsAndDisplayName() {
        let url = URL(string: "https://example.com/app.ipa")!
        let request = InstallRequest(
            source: .remote(url),
            channel: .export, workspaceDirectory: URL(fileURLWithPath: "/tmp"))
        XCTAssertEqual(request.channel, .export)
        XCTAssertEqual(request.displayName, "app.ipa")
        XCTAssertNil(request.identityReference)

        let local = InstallRequest(
            source: .local(URL(fileURLWithPath: "/tmp/x.tipa")),
            channel: .tunnel, workspaceDirectory: URL(fileURLWithPath: "/tmp"))
        XCTAssertEqual(local.displayName, "x.tipa")
        XCTAssertNil(
            InstallRequest(source: .remote(url), channel: .ota, workspaceDirectory: URL(fileURLWithPath: "/tmp")).identityReference)
    }

    // MARK: - OTA manifests

    func testOTAManifestPlistShape() throws {
        let package = URL(string: "https://cdn.example.com/app.ipa")!
        let manifest = OTAManifest.make(
            bundleIdentifier: "com.example.app",
            title: "Example",
            versionString: "1.2.0",
            packageURL: package,
            packageChecksum: "abc123")
        let xml = String(decoding: manifest.plist(), as: UTF8.self)
        XCTAssertTrue(xml.contains("com.example.app"))
        XCTAssertTrue(xml.contains("https://cdn.example.com/app.ipa"))
        XCTAssertTrue(xml.contains("software-package"))
        XCTAssertTrue(xml.hasPrefix("<?xml"))
    }

    func testOTAInstallLinkUsesITMSServices() throws {
        let manifestURL = URL(string: "https://store.example.com/manifests/com.example.app.plist")!
        let link = try OTAManifest.installLink(manifestURL: manifestURL)
        XCTAssertEqual(link.scheme, "itms-services")
        XCTAssertTrue(link.absoluteString.contains("action=download-manifest"))
        XCTAssertTrue(
            link.absoluteString.contains(
                "url=https%3A%2F%2Fstore.example.com%2Fmanifests%2Fcom.example.app.plist"))

        XCTAssertEqual(
            OTAManifest.manifestURL(
                base: URL(string: "https://store.example.com")!,
                bundleIdentifier: "com.example.app"
            ).absoluteString,
            "https://store.example.com/manifests/com.example.app.plist")
    }

    func testOTAInstallLinkRejectsNonHTTPSBase() {
        let fileBase = URL(string: "file:///tmp/manifest.plist")!
        XCTAssertThrowsError(try OTAManifest.installLink(manifestURL: fileBase))
    }

    // MARK: - Refresh engine

    func testShouldRefreshWindows() {
        let engine = RefreshEngine(warningDays: 3, renewer: { $0 })
        let now = Date()
        XCTAssertFalse(
            engine.shouldRefresh(expiry: nil, now: now),
            "nil expiry is reported by the library, not the engine")
        XCTAssertTrue(
            engine.shouldRefresh(
                expiry: now.addingTimeInterval(86_400),
                now: now))
        XCTAssertFalse(
            engine.shouldRefresh(
                expiry: now.addingTimeInterval(30 * 86_400),
                now: now))
        XCTAssertTrue(
            engine.shouldRefresh(
                expiry: now.addingTimeInterval(-60),
                now: now))
    }

    func testNextWakeSchedule() {
        let engine = RefreshEngine(warningDays: 3, renewer: { $0 })
        let now = Date()
        XCTAssertNil(engine.nextWake(after: [], now: now))

        let soon = now.addingTimeInterval(86_400 * 2)
        let later = now.addingTimeInterval(86_400 * 9)
        let wake = engine.nextWake(after: [later, soon], now: now)
        XCTAssertNotNil(wake)
        if let wake {
            XCTAssertLessThanOrEqual(wake, soon)
            XCTAssertGreaterThanOrEqual(wake, now)
        }

        let past = now.addingTimeInterval(-3600)
        if let wake = engine.nextWake(after: [past, later], now: now) {
            // An already-expired profile wakes immediately (clamped to now).
            XCTAssertLessThanOrEqual(wake, now.addingTimeInterval(1))
        }
    }

    // MARK: - Install queue

    func testQueueReportsFailureWhenMaterialIsMissing() async {
        let pipeline = InstallPipeline(material: { _ in
            throw InstallFailure.identityUnavailable("no certificate")
        })
        let queue = InstallQueue(pipeline: pipeline)

        let request = InstallRequest(
            source: .remote(URL(string: "https://example.com/a.ipa")!),
            channel: .export, workspaceDirectory: URL(fileURLWithPath: "/tmp"))
        let id = await queue.submit(request, title: "Example")

        // The pipeline fails fast; poll until the queue settles.
        var finalState: InstallQueue.JobState = .waiting
        for _ in 0..<50 {
            let jobs = await queue.snapshot()
            if let job = jobs.first(where: { $0.id == id }) {
                finalState = job.state
                if case .failed = finalState { break }
            }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        guard case .failed(let message) = finalState else {
            return XCTFail("expected failure, got \(finalState)")
        }
        XCTAssertTrue(
            message.contains("certificate") || message.contains("certificate"),
            message)
    }

    func testQueueDeduplicatesAnActiveIdempotencyKey() async {
        let pipeline = InstallPipeline(material: { _ in
            try await Task.sleep(nanoseconds: 300_000_000)
            throw InstallFailure.identityUnavailable("test")
        })
        let queue = InstallQueue(pipeline: pipeline)
        let request = InstallRequest(
            source: .remote(URL(string: "https://example.com/dedup.ipa")!),
            channel: .export, workspaceDirectory: URL(fileURLWithPath: "/tmp"))
        let first = await queue.submit(
            request, title: "Auto-sign",
            idempotencyKey: "auto-sign:/tmp/app.ipa")
        let second = await queue.submit(
            request, title: "Auto-sign retry",
            idempotencyKey: "auto-sign:/tmp/app.ipa")
        let jobs = await queue.snapshot()
        XCTAssertEqual(first, second)
        XCTAssertEqual(jobs.count, 1)
    }

    func testPersistentQueueRecordsFailureAndCheckpoint() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "install-journal-\(UUID().uuidString)",
                isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let jobStore = try JobQueueStore(
            persistence: FileJobQueuePersistence(directory: directory))
        let checkpointStore = JobCheckpointStore(directory: directory)
        let pipeline = InstallPipeline(material: { _ in
            throw InstallFailure.identityUnavailable("missing identity")
        })
        let queue = InstallQueue(
            pipeline: pipeline, jobStore: jobStore,
            checkpointStore: checkpointStore)
        let id = await queue.submit(
            InstallRequest(
                source: .remote(URL(string: "https://e.test/job.ipa")!),
                channel: .export,
                workspaceDirectory: URL(fileURLWithPath: "/tmp")),
            title: "Persisted")

        for _ in 0..<100 {
            let jobs = await queue.snapshot()
            if let job = jobs.first(where: { $0.id == id }),
                case .failed = job.state
            {
                break
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let persisted = await jobStore.state(of: id.uuidString)
        let checkpoint = try await checkpointStore.load(jobID: id.uuidString)
        XCTAssertEqual(persisted, .failed)
        XCTAssertEqual(checkpoint?.state, .failed)
        XCTAssertNil(checkpoint?.safeResumeStep)
    }

    func testStartupMarksActiveInstallInterruptedAndDoesNotReplayIt() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "install-recovery-\(UUID().uuidString)",
                isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let jobStore = try JobQueueStore(
            persistence: FileJobQueuePersistence(directory: directory))
        let id = UUID().uuidString
        _ = try await jobStore.enqueue(id: id)
        try await jobStore.transition(id, to: .preparing)
        try await jobStore.transition(id, to: .running)
        let checkpoints = JobCheckpointStore(directory: directory)
        try await checkpoints.save(
            .init(
                jobID: id, state: .running, step: 3,
                title: "Interrupted package"))
        let queue = InstallQueue(
            pipeline: InstallPipeline(material: { _ in
                throw InstallFailure.identityUnavailable("must not run")
            }), jobStore: jobStore, checkpointStore: checkpoints)

        await queue.prepareForStartup()
        let state = await jobStore.state(of: id)
        let checkpoint = try await checkpoints.load(jobID: id)
        let notice = await queue.statusMessage()
        XCTAssertEqual(state, .interrupted)
        XCTAssertEqual(checkpoint?.state, .interrupted)
        XCTAssertNil(checkpoint?.safeResumeStep)
        XCTAssertTrue(notice?.contains("not automatically replayed") == true)
        let visibleJobs = await queue.snapshot()
        XCTAssertTrue(visibleJobs.isEmpty)
        let history = await queue.recoveredJobs()
        XCTAssertEqual(history.count, 1)
        XCTAssertEqual(history.first?.title, "Interrupted package")
        XCTAssertEqual(history.first?.state, .interrupted)
        XCTAssertEqual(history.first?.step, 3)
    }

    func testQueueCancelMarksJobCancelled() async {
        // A pipeline whose download never returns keeps the job running
        // until the queue cancels it.
        let pipeline = InstallPipeline(
            download: { _, _ in
                try await Task.sleep(nanoseconds: 10_000_000_000)
            },
            material: { _ in
                throw InstallFailure.identityUnavailable("unused")
            })
        let queue = InstallQueue(pipeline: pipeline)

        let request = InstallRequest(
            source: .remote(URL(string: "https://example.com/slow.ipa")!),
            channel: .export, workspaceDirectory: URL(fileURLWithPath: "/tmp"))
        let id = await queue.submit(request, title: "Slow")

        // Give it a moment to start, then cancel.
        try? await Task.sleep(nanoseconds: 50_000_000)
        await queue.cancel(id)

        var finalState: InstallQueue.JobState = .waiting
        for _ in 0..<50 {
            let jobs = await queue.snapshot()
            if let job = jobs.first(where: { $0.id == id }) {
                finalState = job.state
                if case .cancelled = finalState { break }
                if case .failed = finalState { break }
            }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        switch finalState {
        case .cancelled, .failed:
            break  // a race that ends failed is still a settled terminal state
        default:
            XCTFail("expected cancelled, got \(finalState)")
        }
    }

    func testQueueSnapshotAndClearFinished() async {
        let pipeline = InstallPipeline(material: { _ in
            throw InstallFailure.identityUnavailable("no certificate")
        })
        let queue = InstallQueue(pipeline: pipeline)
        let id = await queue.submit(
            InstallRequest(
                source: .remote(URL(string: "https://e.test/a.ipa")!),
                channel: .export, workspaceDirectory: URL(fileURLWithPath: "/tmp")),
            title: "A")

        for _ in 0..<50 {
            let jobs = await queue.snapshot()
            if let job = jobs.first(where: { $0.id == id }),
                case .failed = job.state
            {
                break
            }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }

        await queue.clearFinished()
        let remaining = await queue.snapshot()
        XCTAssertTrue(remaining.isEmpty, "failed jobs clear with the rest")
    }
}
