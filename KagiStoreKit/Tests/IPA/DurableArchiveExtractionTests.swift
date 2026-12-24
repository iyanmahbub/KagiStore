//
//  DurableArchiveExtractionTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import XCTest
@testable import KagiStoreKit

final class DurableArchiveExtractionTests: XCTestCase {
    private struct Member {
        var name: String
        var bytes: Data
        var unixMode: UInt32 = 0o100_644
    }

    private final class ProgressRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private var storedUpdates: [(Int64, Int64)] = []

        func append(copied: Int64, total: Int64) {
            lock.lock()
            storedUpdates.append((copied, total))
            lock.unlock()
        }

        var updates: [(Int64, Int64)] {
            lock.lock()
            defer { lock.unlock() }
            return storedUpdates
        }
    }

    private func fixture(_ members: [Member]) throws -> (URL, URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("durable-ipa-extraction-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let source = root.appendingPathComponent("fixture.ipa")
        try storedZIP(members).write(to: source)
        return (root, source)
    }

    private func makeStore(
        under root: URL,
        limits: ArchiveExtractionLimits = .standard
    ) throws -> DurableArchiveExtractionStore {
        try DurableArchiveExtractionStore(
            rootDirectory: root.appendingPathComponent("sessions", isDirectory: true),
            limits: limits)
    }

    func testNormalExtractionPublishesOnlyVerifiedOutput() throws {
        let payload = Data("verified payload".utf8)
        let (root, source) = try fixture([
            Member(name: "Payload/Demo.app/Info.plist", bytes: Data("plist".utf8)),
            Member(name: "Payload/Demo.app/data.bin", bytes: payload),
        ])
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try makeStore(under: root)
        let session = try store.prepare(from: source)
        XCTAssertThrowsError(try store.completedOutput(for: session.id))

        let result = try store.run(session.id)
        XCTAssertEqual(result.session.state, .completed)
        XCTAssertEqual(result.session.completedMembers, 2)
        XCTAssertEqual(
            try Data(contentsOf: result.outputDirectory
                .appendingPathComponent("Payload/Demo.app/data.bin")),
            payload)
        XCTAssertEqual(try store.completedOutput(for: session.id), result.outputDirectory)
    }

    func testCheckpointSurvivesStoreRecreationAndResumesAfterWorkerInterruption() async throws {
        let (root, source) = try fixture([
            Member(name: "Payload/Demo.app/a", bytes: Data("a".utf8)),
            Member(name: "Payload/Demo.app/b", bytes: Data("b".utf8)),
            Member(name: "Payload/Demo.app/c", bytes: Data("c".utf8)),
        ])
        defer { try? FileManager.default.removeItem(at: root) }
        let firstStore = try makeStore(under: root)
        let session = try firstStore.prepare(from: source)
        let control = ArchiveExtractionControl()
        let reachedBoundary = DispatchSemaphore(value: 0)
        let task = Task.detached {
            try firstStore.run(session.id, control: control, onProgress: { update in
                if update.completedMembers == 1 {
                    control.pause()
                    reachedBoundary.signal()
                }
            })
        }

        XCTAssertEqual(reachedBoundary.wait(timeout: .now() + 10), .success)
        let deadline = Date().addingTimeInterval(3)
        while !control.isWaitingForResume && Date() < deadline {
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        XCTAssertTrue(control.isWaitingForResume)
        XCTAssertThrowsError(try firstStore.completedOutput(for: session.id))

        // Stop the worker, then restore the persisted in-flight marker that
        // an abrupt process exit would leave (without running startup recovery).
        control.cancel()
        do { _ = try await task.value } catch { }
        let checkpointURL = firstStore.rootDirectory
            .appendingPathComponent(session.id.uuidString, isDirectory: true)
            .appendingPathComponent("checkpoint.json")
        var checkpoint = try XCTUnwrap(
            try JSONSerialization.jsonObject(with: Data(contentsOf: checkpointURL))
                as? [String: Any])
        checkpoint["state"] = DurableArchiveExtractionStore.State.extracting.rawValue
        try JSONSerialization.data(withJSONObject: checkpoint, options: [.sortedKeys])
            .write(to: checkpointURL, options: .atomic)

        let restartedStore = try makeStore(under: root)
        let recovered = try XCTUnwrap(try restartedStore.sessions().first)
        XCTAssertEqual(recovered.id, session.id)
        XCTAssertEqual(recovered.state, .interrupted)
        XCTAssertEqual(recovered.completedMembers, 1)

        let result = try restartedStore.run(session.id)
        XCTAssertEqual(result.session.state, .completed)
        XCTAssertEqual(result.session.completedMembers, 3)
    }

    func testReadyToCommitCheckpointRecoversOutputAfterAtomicPromotion() throws {
        let payload = Data("promoted bytes".utf8)
        let (root, source) = try fixture([
            Member(name: "Payload/Demo.app/a", bytes: payload),
        ])
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try makeStore(under: root)
        let session = try store.prepare(from: source)
        let completed = try store.run(session.id)
        let checkpointURL = store.rootDirectory
            .appendingPathComponent(session.id.uuidString, isDirectory: true)
            .appendingPathComponent("checkpoint.json")
        var checkpoint = try XCTUnwrap(
            try JSONSerialization.jsonObject(with: Data(contentsOf: checkpointURL))
                as? [String: Any])
        checkpoint["state"] = DurableArchiveExtractionStore.State.readyToCommit.rawValue
        try JSONSerialization.data(withJSONObject: checkpoint, options: [.sortedKeys])
            .write(to: checkpointURL, options: .atomic)

        let restartedStore = try makeStore(under: root)
        let recovered = try restartedStore.run(session.id)
        XCTAssertEqual(recovered.session.state, .completed)
        XCTAssertEqual(recovered.outputDirectory, completed.outputDirectory)
        XCTAssertEqual(
            try Data(contentsOf: recovered.outputDirectory.appendingPathComponent("Payload/Demo.app/a")),
            payload)
    }

    func testTamperedCompletedOutputIsNeverReturnedAsComplete() throws {
        let (root, source) = try fixture([
            Member(name: "Payload/Demo.app/a", bytes: Data("authentic".utf8)),
        ])
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try makeStore(under: root)
        let session = try store.prepare(from: source)
        let result = try store.run(session.id)
        let member = result.outputDirectory.appendingPathComponent("Payload/Demo.app/a")
        try Data("tampered".utf8).write(to: member, options: .atomic)

        XCTAssertThrowsError(try store.completedOutput(for: session.id)) { error in
            XCTAssertEqual(error as? DurableArchiveExtractionStore.ExtractionError, .completedOutputInvalid)
        }
    }

    func testUnsafeResumePrefixIsRejectedAtPreparation() throws {
        let (root, source) = try fixture([
            Member(name: "Payload/Demo.app/a", bytes: Data("a".utf8)),
        ])
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try makeStore(under: root)
        XCTAssertThrowsError(try store.prepare(from: source, prefix: "../")) { error in
            XCTAssertEqual(error as? DurableArchiveExtractionStore.ExtractionError, .unsafePrefix)
        }
        XCTAssertTrue(try store.sessions().isEmpty)
    }

    func testChangedSnapshotIsRejectedBeforeResume() throws {
        let (root, source) = try fixture([
            Member(name: "Payload/Demo.app/a", bytes: Data("original".utf8)),
        ])
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try makeStore(under: root)
        let session = try store.prepare(from: source)
        let snapshot = store.rootDirectory
            .appendingPathComponent(session.id.uuidString, isDirectory: true)
            .appendingPathComponent("source.snapshot")
        try Data("changed source".utf8).write(to: snapshot, options: .atomic)

        XCTAssertThrowsError(try store.run(session.id)) { error in
            XCTAssertTrue(error is DurableArchiveExtractionStore.ExtractionError)
        }
        XCTAssertEqual(try store.sessions().first?.state, .corrupted)
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: store.rootDirectory.appendingPathComponent(session.id.uuidString)
                .appendingPathComponent("output").path))
    }

    func testCorruptCheckpointIsReportedAndNotResumed() throws {
        let (root, source) = try fixture([
            Member(name: "Payload/Demo.app/a", bytes: Data("a".utf8)),
        ])
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try makeStore(under: root)
        let session = try store.prepare(from: source)
        let checkpoint = store.rootDirectory
            .appendingPathComponent(session.id.uuidString, isDirectory: true)
            .appendingPathComponent("checkpoint.json")
        try Data("{ definitely not json".utf8).write(to: checkpoint, options: .atomic)

        let recovered = try XCTUnwrap(try store.sessions().first)
        XCTAssertEqual(recovered.state, .corrupted)
        XCTAssertThrowsError(try store.run(session.id))
    }

    func testTruncatedAndIncompatibleCheckpointMetadataAreRejected() throws {
        for checkpointBytes in [
            Data("{\"version\":2,".utf8),
            Data("{\"version\":999}".utf8),
        ] {
            let (root, source) = try fixture([
                Member(name: "Payload/Demo.app/a", bytes: Data("a".utf8)),
            ])
            defer { try? FileManager.default.removeItem(at: root) }
            let store = try makeStore(under: root)
            let session = try store.prepare(from: source)
            let checkpoint = store.rootDirectory
                .appendingPathComponent(session.id.uuidString, isDirectory: true)
                .appendingPathComponent("checkpoint.json")
            try checkpointBytes.write(to: checkpoint, options: .atomic)

            XCTAssertEqual(try store.sessions().first?.state, .corrupted)
            XCTAssertThrowsError(try store.run(session.id))
        }
    }

    func testCheckpointIsBoundToItsExtractionDestination() throws {
        let (root, source) = try fixture([
            Member(name: "Payload/Demo.app/a", bytes: Data("a".utf8)),
        ])
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try makeStore(under: root)
        let session = try store.prepare(from: source)
        let checkpointURL = store.rootDirectory
            .appendingPathComponent(session.id.uuidString, isDirectory: true)
            .appendingPathComponent("checkpoint.json")
        var checkpoint = try XCTUnwrap(
            try JSONSerialization.jsonObject(with: Data(contentsOf: checkpointURL))
                as? [String: Any])
        checkpoint["destinationPathSHA256"] = String(repeating: "0", count: 64)
        try JSONSerialization.data(withJSONObject: checkpoint, options: [.sortedKeys])
            .write(to: checkpointURL, options: .atomic)

        XCTAssertEqual(try store.sessions().first?.state, .corrupted)
        XCTAssertThrowsError(try store.run(session.id))
    }

    func testCompletedMemberCheckpointMustMatchArchiveAndStagingFile() throws {
        let (root, source) = try fixture([
            Member(name: "Payload/Demo.app/a", bytes: Data("a".utf8)),
        ])
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try makeStore(under: root)
        let session = try store.prepare(from: source)
        let checkpointURL = store.rootDirectory
            .appendingPathComponent(session.id.uuidString, isDirectory: true)
            .appendingPathComponent("checkpoint.json")
        var checkpoint = try XCTUnwrap(
            try JSONSerialization.jsonObject(with: Data(contentsOf: checkpointURL))
                as? [String: Any])
        checkpoint["completedNames"] = ["Payload/Demo.app/ghost"]
        try JSONSerialization.data(withJSONObject: checkpoint, options: [.sortedKeys])
            .write(to: checkpointURL, options: .atomic)

        XCTAssertThrowsError(try store.run(session.id))
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: store.rootDirectory.appendingPathComponent(session.id.uuidString)
                .appendingPathComponent("output").path))
    }

    func testInterruptedMemberPartialIsRemovedBeforeResume() throws {
        let payload = Data("recover after partial member write".utf8)
        let (root, source) = try fixture([
            Member(name: "Payload/Demo.app/a", bytes: payload),
        ])
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try makeStore(under: root)
        let session = try store.prepare(from: source)
        let staging = store.rootDirectory
            .appendingPathComponent(session.id.uuidString, isDirectory: true)
            .appendingPathComponent("staging", isDirectory: true)
            .appendingPathComponent("Payload/Demo.app", isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        let partial = staging.appendingPathComponent(".kagistore-extract-crash.partial")
        try Data(repeating: 0x41, count: 64).write(to: partial)

        let result = try store.run(session.id)
        XCTAssertEqual(result.session.state, .completed)
        XCTAssertFalse(FileManager.default.fileExists(atPath: partial.path))
        XCTAssertEqual(
            try Data(contentsOf: result.outputDirectory.appendingPathComponent("Payload/Demo.app/a")),
            payload)
    }

    func testUnsafePathAndConflictingMembersAreRejectedBeforeOutput() throws {
        for members in [
            [Member(name: "../escaped", bytes: Data("x".utf8))],
            [Member(name: "/absolute/escaped", bytes: Data("x".utf8))],
            [
                Member(name: "Payload/Demo.app/same", bytes: Data("first".utf8)),
                Member(name: "Payload/Demo.app/same", bytes: Data("second".utf8)),
            ],
            [
                Member(name: "Payload/Demo.app/Name", bytes: Data("first".utf8)),
                Member(name: "Payload/Demo.app/name", bytes: Data("second".utf8)),
            ],
            [
                Member(name: "Payload/Demo.app/node", bytes: Data("file".utf8)),
                Member(name: "Payload/Demo.app/node/child", bytes: Data("child".utf8)),
            ],
        ] {
            let (root, source) = try fixture(members)
            defer { try? FileManager.default.removeItem(at: root) }
            let store = try makeStore(under: root)
            let session = try store.prepare(from: source)
            XCTAssertThrowsError(try store.run(session.id))
            XCTAssertFalse(FileManager.default.fileExists(
                atPath: store.rootDirectory.appendingPathComponent(session.id.uuidString)
                    .appendingPathComponent("output").path))
        }
    }

    func testCorruptedMemberChecksumDoesNotPublishOutput() throws {
        let (root, source) = try fixture([
            Member(name: "Payload/Demo.app/a", bytes: Data("authentic".utf8)),
        ])
        defer { try? FileManager.default.removeItem(at: root) }
        var archive = try Data(contentsOf: source)
        let original = try XCTUnwrap(archive.range(of: Data("authentic".utf8)))
        archive.replaceSubrange(original, with: Data("tampered!".utf8))
        try archive.write(to: source, options: .atomic)

        let store = try makeStore(under: root)
        let session = try store.prepare(from: source)
        XCTAssertThrowsError(try store.run(session.id))
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: store.rootDirectory.appendingPathComponent(session.id.uuidString)
                .appendingPathComponent("output").path))
    }

    func testSymlinkMemberIsRejected() throws {
        let (root, source) = try fixture([
            Member(name: "Payload/Demo.app/link", bytes: Data("target".utf8), unixMode: 0o120_777),
        ])
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try makeStore(under: root)
        let session = try store.prepare(from: source)
        XCTAssertThrowsError(try store.run(session.id))
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: store.rootDirectory.appendingPathComponent(session.id.uuidString)
                .appendingPathComponent("output").path))
    }

    func testReplacedStagingDirectorySymlinkIsRejected() throws {
        let (root, source) = try fixture([
            Member(name: "Payload/Demo.app/a", bytes: Data("safe".utf8)),
        ])
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try makeStore(under: root)
        let session = try store.prepare(from: source)
        let sessionRoot = store.rootDirectory
            .appendingPathComponent(session.id.uuidString, isDirectory: true)
        let staging = sessionRoot.appendingPathComponent("staging", isDirectory: true)
        let outside = root.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: false)
        try FileManager.default.removeItem(at: staging)
        try FileManager.default.createSymbolicLink(at: staging, withDestinationURL: outside)

        XCTAssertThrowsError(try store.run(session.id))
        XCTAssertEqual(try store.sessions().first?.state, .corrupted)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(
            at: outside, includingPropertiesForKeys: nil).isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: sessionRoot.appendingPathComponent("output").path))
    }

    func testConcurrentStoreInstanceCannotRunOrInterruptActiveSession() async throws {
        let (root, source) = try fixture([
            Member(name: "Payload/Demo.app/a", bytes: Data("a".utf8)),
            Member(name: "Payload/Demo.app/b", bytes: Data("b".utf8)),
        ])
        defer { try? FileManager.default.removeItem(at: root) }
        let firstStore = try makeStore(under: root)
        let secondStore = try makeStore(under: root)
        let session = try firstStore.prepare(from: source)
        let control = ArchiveExtractionControl()
        let firstMemberDone = DispatchSemaphore(value: 0)
        let task = Task.detached {
            try firstStore.run(session.id, control: control, onProgress: { update in
                if update.completedMembers == 1 {
                    control.pause()
                    firstMemberDone.signal()
                }
            })
        }
        XCTAssertEqual(firstMemberDone.wait(timeout: .now() + 10), .success)
        let deadline = Date().addingTimeInterval(3)
        while !control.isWaitingForResume && Date() < deadline {
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        XCTAssertTrue(control.isWaitingForResume)

        XCTAssertThrowsError(try secondStore.run(session.id)) { error in
            XCTAssertEqual(error as? DurableArchiveExtractionStore.ExtractionError, .sessionBusy)
        }
        XCTAssertEqual(try secondStore.sessions().first?.state, .extracting)
        control.cancel()
        do { _ = try await task.value } catch { }
        XCTAssertEqual(try secondStore.sessions().first?.state, .interrupted)
        XCTAssertEqual(try secondStore.run(session.id).session.state, .completed)
    }

    func testResourceLimitViolationDoesNotPublishOutput() throws {
        let (root, source) = try fixture([
            Member(name: "Payload/Demo.app/large", bytes: Data(repeating: 0x44, count: 4096)),
        ])
        defer { try? FileManager.default.removeItem(at: root) }
        let limits = ArchiveExtractionLimits(
            maximumEntryCount: 10,
            maximumEntryBytes: 128,
            maximumTotalBytes: 1024,
            minimumFreeBytes: 0)
        let store = try makeStore(under: root, limits: limits)
        let session = try store.prepare(from: source)
        XCTAssertThrowsError(try store.run(session.id))
        XCTAssertEqual(try store.sessions().first?.state, .failed)
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: store.rootDirectory.appendingPathComponent(session.id.uuidString)
                .appendingPathComponent("output").path))
    }

    func testEntryCountAndAggregateExpandedSizeLimitsRejectArchive() throws {
        for limits in [
            ArchiveExtractionLimits(
                maximumEntryCount: 1,
                maximumEntryBytes: 1_024,
                maximumTotalBytes: 4_096,
                minimumFreeBytes: 0),
            ArchiveExtractionLimits(
                maximumEntryCount: 10,
                maximumEntryBytes: 1_024,
                maximumTotalBytes: 8,
                minimumFreeBytes: 0),
        ] {
            let (root, source) = try fixture([
                Member(name: "Payload/Demo.app/a", bytes: Data("12345678".utf8)),
                Member(name: "Payload/Demo.app/b", bytes: Data("abcdefgh".utf8)),
            ])
            defer { try? FileManager.default.removeItem(at: root) }
            let store = try makeStore(under: root, limits: limits)
            let session = try store.prepare(from: source)
            XCTAssertThrowsError(try store.run(session.id))
            XCTAssertFalse(FileManager.default.fileExists(
                atPath: store.rootDirectory.appendingPathComponent(session.id.uuidString)
                    .appendingPathComponent("output").path))
        }
    }

    func testPreparationReportsSourceCopyProgressThroughCompletion() throws {
        let payload = Data(repeating: 0x5a, count: 32 * 1_024)
        let (root, source) = try fixture([
            Member(name: "Payload/Demo.app/data.bin", bytes: payload),
        ])
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try makeStore(under: root)
        let recorder = ProgressRecorder()

        let session = try store.prepare(from: source, onCopyProgress: { copied, total in
            recorder.append(copied: copied, total: total)
        })

        let updates = recorder.updates
        XCTAssertFalse(updates.isEmpty)
        let sourceSize = Int64(try Data(contentsOf: source).count)
        XCTAssertEqual(updates.last?.0, sourceSize)
        XCTAssertEqual(updates.last?.1, sourceSize)
        XCTAssertTrue(zip(updates, updates.dropFirst()).allSatisfy { pair in
            pair.0.0 <= pair.1.0
        })
        try store.discard(session.id)
    }

    func testAbandonedWorkspaceCleanupDoesNotDeleteActivePreparation() async throws {
        let (root, source) = try fixture([
            Member(name: "Payload/Demo.app/a", bytes: Data("source".utf8)),
        ])
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try makeStore(under: root)
        let copying = DispatchSemaphore(value: 0)
        let continueCopy = DispatchSemaphore(value: 0)
        let task = Task.detached {
            try store.prepare(from: source, onCopyProgress: { _, _ in
                copying.signal()
                continueCopy.wait()
            })
        }
        XCTAssertEqual(copying.wait(timeout: .now() + 10), .success)
        try store.cleanupAbandonedData(olderThan: -1)
        let creatingDirectories = try FileManager.default.contentsOfDirectory(
            at: store.rootDirectory,
            includingPropertiesForKeys: nil,
            options: [])
        XCTAssertTrue(creatingDirectories.contains {
            $0.lastPathComponent.hasPrefix(".creating-")
        })

        continueCopy.signal()
        let session = try await task.value
        try store.discard(session.id)
    }

    func testExplicitCancellationDeletesSessionAfterWorkerStops() async throws {
        let (root, source) = try fixture([
            Member(name: "Payload/Demo.app/a", bytes: Data("a".utf8)),
            Member(name: "Payload/Demo.app/b", bytes: Data("b".utf8)),
        ])
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try makeStore(under: root)
        let session = try store.prepare(from: source)
        let task = Task.detached {
            try store.run(session.id, onProgress: { update in
                if update.completedMembers == 1 {
                    store.cancelAndDiscard(session.id)
                }
            })
        }
        do { _ = try await task.value } catch { }
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: store.rootDirectory.appendingPathComponent(session.id.uuidString).path))
        XCTAssertTrue(try store.sessions().isEmpty)
    }

    private func storedZIP(_ members: [Member]) -> Data {
        var data = Data()
        var records: [(name: Data, bytes: Data, crc: UInt32, mode: UInt32, offset: UInt32)] = []
        for member in members {
            let name = Data(member.name.utf8)
            let crc = crc32(member.bytes)
            let offset = UInt32(data.count)
            data.le32(0x04034B50)
            data.le16(20); data.le16(0); data.le16(0)
            data.le16(0); data.le16(0)
            data.le32(crc)
            data.le32(UInt32(member.bytes.count)); data.le32(UInt32(member.bytes.count))
            data.le16(UInt16(name.count)); data.le16(0)
            data.append(name); data.append(member.bytes)
            records.append((name, member.bytes, crc, member.unixMode, offset))
        }
        let centralOffset = UInt32(data.count)
        for record in records {
            data.le32(0x02014B50)
            data.le16(0x0314); data.le16(20)
            data.le16(0); data.le16(0); data.le16(0); data.le16(0)
            data.le32(record.crc)
            data.le32(UInt32(record.bytes.count)); data.le32(UInt32(record.bytes.count))
            data.le16(UInt16(record.name.count)); data.le16(0); data.le16(0)
            data.le16(0); data.le16(0)
            data.le32(record.mode << 16)
            data.le32(record.offset)
            data.append(record.name)
        }
        let centralSize = UInt32(data.count) - centralOffset
        data.le32(0x06054B50)
        data.le16(0); data.le16(0)
        data.le16(UInt16(records.count)); data.le16(UInt16(records.count))
        data.le32(centralSize); data.le32(centralOffset); data.le16(0)
        return data
    }

    private func crc32(_ data: Data) -> UInt32 {
        var value: UInt32 = 0xFFFF_FFFF
        for byte in data {
            value ^= UInt32(byte)
            for _ in 0..<8 {
                value = (value & 1) == 1 ? (value >> 1) ^ 0xEDB8_8320 : value >> 1
            }
        }
        return ~value
    }
}

private extension Data {
    mutating func le16(_ value: UInt16) {
        append(UInt8(value & 0xFF))
        append(UInt8((value >> 8) & 0xFF))
    }

    mutating func le32(_ value: UInt32) {
        append(UInt8(value & 0xFF))
        append(UInt8((value >> 8) & 0xFF))
        append(UInt8((value >> 16) & 0xFF))
        append(UInt8((value >> 24) & 0xFF))
    }
}
