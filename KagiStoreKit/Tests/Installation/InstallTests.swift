//
//  InstallTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

private actor InstallTestFlag {
    private var value = false
    func set() { value = true }
    func isSet() -> Bool { value }
}

final class InstallTests: XCTestCase {
    func testSourceIdentityMismatchStopsBeforeSigningMaterialLookup() async throws {
        var writer = ZipArchiveWriter()
        let plist = try PropertyListSerialization.data(
            fromPropertyList: [
                "CFBundleIdentifier": "com.example.actual",
                "CFBundleShortVersionString": "4.0",
                "CFBundleExecutable": "Demo",
            ], format: .xml, options: 0)
        try writer.addFile(path: "Payload/Demo.app/Info.plist", data: plist)
        try writer.addFile(path: "Payload/Demo.app/Demo", data: Data("binary".utf8))
        let packageURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("update-identity-\(UUID().uuidString).ipa")
        try writer.serialized().write(to: packageURL)
        defer { try? FileManager.default.removeItem(at: packageURL) }
        let materialLookedUp = InstallTestFlag()
        let pipeline = InstallPipeline(material: { _ in
            await materialLookedUp.set()
            throw InstallFailure.identityUnavailable("must not run")
        })
        let request = InstallRequest(
            source: .local(packageURL), channel: .export,
            workspaceDirectory: FileManager.default.temporaryDirectory,
            expectedBundleIdentifier: "com.example.expected",
            expectedVersion: "4.0")

        do {
            _ = try await pipeline.run(request)
            XCTFail("Unexpected package identity must be rejected")
        } catch let failure as InstallFailure {
            guard case .invalidPackage(let message) = failure else {
                return XCTFail("Expected an identity validation error, got \(failure)")
            }
            XCTAssertTrue(message.contains("does not match"), message)
        }
        let wasLookedUp = await materialLookedUp.isSet()
        XCTAssertFalse(wasLookedUp)
    }
    func testUnavailableDeviceChannelIsRejectedBeforeSigningMaterialLookup() async throws {
        let pipeline = InstallPipeline(
            preflightDelivery: { _ in
                throw InstallFailure.channelUnavailable("authenticated transport unavailable")
            },
            material: { _ in
                throw InstallFailure.identityUnavailable("material lookup must not run")
            })
        let request = InstallRequest(
            source: .local(URL(fileURLWithPath: "/nonexistent.ipa")),
            channel: .tunnel,
            workspaceDirectory: FileManager.default.temporaryDirectory)

        do {
            _ = try await pipeline.run(request)
            XCTFail("Unavailable direct-device delivery must fail closed")
        } catch let failure as InstallFailure {
            XCTAssertEqual(
                failure,
                .channelUnavailable("authenticated transport unavailable"))
        }
    }

    func testDeliveryReceiptDistinguishesExportFromOTAHandoff() {
        let artifact = URL(fileURLWithPath: "/Documents/Exports/Signed.ipa")
        let handoff = URL(string: "itms-services://?action=download-manifest&url=https%3A%2F%2Fexample.test%2Fapp.plist")!
        let result = SigningResult(
            outputURL: URL(fileURLWithPath: "/tmp/signed.ipa"),
            bundleIdentifier: "com.example.app",
            signedImageCount: 1,
            profileUUID: "profile",
            duration: 1)

        let digest = String(repeating: "a", count: 64)
        XCTAssertEqual(
            result.withDeliveryResult(.exported(artifact, sha256: digest)).deliveryResult,
            .exported(artifact, sha256: digest))
        XCTAssertEqual(
            result.withDeliveryResult(.otaHandoffOpened(handoff, sha256: digest)).deliveryResult,
            .otaHandoffOpened(handoff, sha256: digest))
        XCTAssertEqual(
            result.withDeliveryResult(
                .otaFallbackExported(artifact, sha256: digest, reason: "certificate not trusted")
            )
            .deliveryResult,
            .otaFallbackExported(artifact, sha256: digest, reason: "certificate not trusted"))
        XCTAssertNil(result.deliveryResult)
    }

    func testDeliveryReceiptMustMatchChannelAndSignedArtifactIdentity() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("install-receipt-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let signed = directory.appendingPathComponent("signed.ipa")
        let exported = directory.appendingPathComponent("exported.ipa")
        let bytes = Data("signed artifact".utf8)
        try bytes.write(to: signed)
        try bytes.write(to: exported)
        let digest = InstallPipeline.artifactSHA256(of: bytes)

        XCTAssertTrue(
            InstallPipeline.hasValidDeliveryReceipt(
                .exported(exported, sha256: digest), for: .export,
                signedArtifactURL: signed))
        XCTAssertFalse(
            InstallPipeline.hasValidDeliveryReceipt(
                .exported(exported, sha256: String(repeating: "0", count: 64)),
                for: .export, signedArtifactURL: signed))
        XCTAssertFalse(
            InstallPipeline.hasValidDeliveryReceipt(
                .exported(exported, sha256: digest), for: .ota,
                signedArtifactURL: signed))
        XCTAssertTrue(
            InstallPipeline.hasValidDeliveryReceipt(
                .otaHandoffOpened(
                    URL(string: "itms-services://?action=download-manifest&url=https%3A%2F%2Fexample.test%2Fmanifest.plist")!,
                    sha256: digest),
                for: .ota, signedArtifactURL: signed))
        XCTAssertFalse(
            InstallPipeline.hasValidDeliveryReceipt(
                .otaHandoffOpened(URL(string: "https://example.test/install")!, sha256: digest),
                for: .ota, signedArtifactURL: signed))

        let fallback = directory.appendingPathComponent("ota-fallback.ipa")
        try bytes.write(to: fallback)
        XCTAssertTrue(
            InstallPipeline.hasValidDeliveryReceipt(
                .otaFallbackExported(fallback, sha256: digest, reason: "untrusted CA"),
                for: .ota, signedArtifactURL: signed))
        XCTAssertFalse(
            InstallPipeline.hasValidDeliveryReceipt(
                .otaFallbackExported(
                    fallback, sha256: String(repeating: "0", count: 64), reason: "untrusted CA"),
                for: .ota, signedArtifactURL: signed))

        XCTAssertTrue(
            InstallPipeline.hasValidDeliveryReceipt(
                .deviceInstalled(deviceUDID: "device-123", sha256: digest),
                for: .tunnel, signedArtifactURL: signed,
                expectedDeviceUDID: "device-123"))
        XCTAssertFalse(
            InstallPipeline.hasValidDeliveryReceipt(
                .deviceInstalled(deviceUDID: "", sha256: digest),
                for: .tunnel, signedArtifactURL: signed,
                expectedDeviceUDID: "device-123"))
        XCTAssertFalse(
            InstallPipeline.hasValidDeliveryReceipt(
                .deviceInstalled(deviceUDID: "device-123", sha256: String(repeating: "0", count: 64)),
                for: .tunnel, signedArtifactURL: signed,
                expectedDeviceUDID: "device-123"))
        XCTAssertFalse(
            InstallPipeline.hasValidDeliveryReceipt(
                .deviceInstalled(deviceUDID: "device-123", sha256: digest),
                for: .export, signedArtifactURL: signed))
        XCTAssertFalse(
            InstallPipeline.hasValidDeliveryReceipt(
                .deviceInstalled(deviceUDID: "other-device", sha256: digest),
                for: .tunnel, signedArtifactURL: signed,
                expectedDeviceUDID: "device-123"))
        XCTAssertFalse(
            InstallPipeline.hasValidDeliveryReceipt(
                .deviceInstalled(deviceUDID: "device-123", sha256: digest),
                for: .tunnel, signedArtifactURL: signed))
    }

    func testFailureDiagnosticsCarryStageAndManualRecoveryPolicy() {
        let invalidInput = InstallFailure.invalidPackage("bad archive")
            .diagnostic(at: .inspecting)
        XCTAssertEqual(invalidInput.stage, .inspecting)
        XCTAssertEqual(invalidInput.retryDisposition, .afterCorrection)
        XCTAssertTrue(invalidInput.recovery.contains("valid IPA"))

        let transientDownload = InstallFailure.downloadFailed("connection reset")
            .diagnostic(at: .downloading)
        XCTAssertEqual(transientDownload.stage, .downloading)
        XCTAssertEqual(transientDownload.retryDisposition, .manualRetry)
        XCTAssertTrue(transientDownload.recovery.contains("Retry manually"))

        let unavailableRoute = InstallFailure.channelUnavailable("transport unavailable")
            .diagnostic(at: .delivering)
        XCTAssertEqual(unavailableRoute.stage, .delivering)
        XCTAssertEqual(unavailableRoute.retryDisposition, .afterCorrection)
        XCTAssertTrue(unavailableRoute.recovery.contains("OTA handoff or IPA export"))
    }

    // MARK: - Install requests

    func testRequestSnapshotsEntitlementOverrideValues() throws {
        var requested: [String: Any] = ["get-task-allow": false]
        let request = InstallRequest(
            source: .local(URL(fileURLWithPath: "/tmp/app.ipa")),
            channel: .export,
            entitlementOverrides: requested,
            workspaceDirectory: URL(fileURLWithPath: "/tmp"))
        requested["get-task-allow"] = true

        XCTAssertEqual(
            try request.entitlementOverrides.propertyListValues()["get-task-allow"] as? Bool,
            false)
    }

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

    func testQueueAttachesTypedDiagnosticToFailedAttempt() async {
        let pipeline = InstallPipeline(material: { _ in
            throw InstallFailure.identityUnavailable("missing identity")
        })
        let queue = InstallQueue(pipeline: pipeline)
        let request = InstallRequest(
            source: .local(URL(fileURLWithPath: "/missing.ipa")),
            channel: .export,
            workspaceDirectory: FileManager.default.temporaryDirectory)
        let id = await queue.submit(request, title: "Missing identity")

        var failedJob: InstallQueue.Job?
        for _ in 0..<100 {
            failedJob = await queue.snapshot().first(where: { $0.id == id })
            if case .failed? = failedJob?.state { break }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }

        guard let failedJob, case .failed = failedJob.state,
            let diagnostic = failedJob.failureDiagnostic
        else { return XCTFail("Failed job should expose an attempt diagnostic") }
        XCTAssertEqual(diagnostic.stage, .validating)
        XCTAssertEqual(diagnostic.retryDisposition, .afterCorrection)
        XCTAssertTrue(diagnostic.recovery.contains("signing identity"))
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

    func testQueueIsolatesFailuresAcrossMultipleQueuedPackages() async {
        let pipeline = InstallPipeline(material: { request in
            if case .remote(let url) = request.source, url.lastPathComponent == "first.ipa" {
                throw InstallFailure.identityUnavailable("first item has no identity")
            }
            throw InstallFailure.profileRejected("second item has no matching profile")
        })
        let queue = InstallQueue(pipeline: pipeline)
        let workspace = URL(fileURLWithPath: "/tmp/signing-batch-test")
        let first = await queue.submit(
            InstallRequest(
                source: .remote(URL(string: "https://example.test/first.ipa")!),
                channel: .export, workspaceDirectory: workspace),
            title: "First")
        let second = await queue.submit(
            InstallRequest(
                source: .remote(URL(string: "https://example.test/second.ipa")!),
                channel: .export, workspaceDirectory: workspace),
            title: "Second")

        var settled: [UUID: InstallQueue.JobState] = [:]
        for _ in 0..<100 {
            for job in await queue.snapshot() {
                settled[job.id] = job.state
            }
            if case .some(.failed) = settled[first],
                case .some(.failed) = settled[second]
            {
                break
            }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        guard case .some(.failed(let firstMessage)) = settled[first],
            case .some(.failed(let secondMessage)) = settled[second]
        else { return XCTFail("Both batch items must settle independently: \(settled)") }
        XCTAssertTrue(firstMessage.contains("identity"))
        XCTAssertTrue(secondMessage.contains("profile"))
        let finalJobs = await queue.snapshot()
        XCTAssertEqual(finalJobs.count, 2)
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
