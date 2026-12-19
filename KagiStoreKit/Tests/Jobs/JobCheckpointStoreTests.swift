import XCTest
@testable import KagiStoreKit

/// Checkpoint round trips and file-name safety.
final class JobCheckpointStoreTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ckpt-\(UUID().uuidString)",
                                    isDirectory: true)
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    func testSaveLoadRoundTrip() async throws {
        let store = JobCheckpointStore(directory: directory)
        let checkpoint = JobCheckpointStore.Checkpoint(
            jobID: "job-1", state: .running, step: 3)
        try await store.save(checkpoint)
        let loaded = try await store.load(jobID: "job-1")
        XCTAssertEqual(loaded?.jobID, "job-1")
        XCTAssertEqual(loaded?.state, .running)
        XCTAssertEqual(loaded?.step, 3)
    }

    func testMissingCheckpointIsNil() async throws {
        let store = JobCheckpointStore(directory: directory)
        let loaded = try await store.load(jobID: "absent")
        XCTAssertNil(loaded)
    }

    func testUnsafeJobIdentifiersAreRefused() async throws {
        let store = JobCheckpointStore(directory: directory)
        for bad in ["../escape", "a/b", "..", "", ".hidden"] {
            do {
                try await store.save(JobCheckpointStore.Checkpoint(
                    jobID: bad, state: .queued, step: 0))
                XCTFail("\(bad) should be refused")
            } catch let error as JobCheckpointStore.CheckpointError {
                XCTAssertEqual(error, .unsafeJobID(bad))
            }
        }
    }

    func testAllReturnsSortedCheckpoints() async throws {
        let store = JobCheckpointStore(directory: directory)
        for id in ["b", "a"] {
            try await store.save(JobCheckpointStore.Checkpoint(
                jobID: id, state: .queued, step: 0))
        }
        let all = try await store.all()
        XCTAssertEqual(all.map(\.jobID), ["a", "b"])
        try await store.remove(jobID: "a")
        let after = try await store.all()
        XCTAssertEqual(after.map(\.jobID), ["b"])
    }
}
