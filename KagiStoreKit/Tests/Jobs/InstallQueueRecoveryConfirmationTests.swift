//
//  InstallQueueRecoveryConfirmationTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import XCTest
@testable import KagiStoreKit

final class InstallQueueRecoveryConfirmationTests: XCTestCase {
    func testRecoveredInstallCompletesOnlyAfterMatchingDeviceAndBundleConfirmation() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let jobID = UUID()
        let deviceUDID = "device-123"
        let bundleIdentifier = "com.example.recovered"
        let jobStore = try JobQueueStore(
            persistence: FileJobQueuePersistence(directory: directory))
        let checkpointStore = JobCheckpointStore(directory: directory)

        _ = try await jobStore.enqueue(id: jobID.uuidString)
        try await jobStore.transition(jobID.uuidString, to: .preparing)
        try await jobStore.transition(jobID.uuidString, to: .running)
        try await jobStore.transition(jobID.uuidString, to: .interrupted)

        let startedAt = Date(timeIntervalSince1970: 100)
        let operation = JobCheckpointStore.Checkpoint.OperationSnapshot(
            bundleIdentifier: bundleIdentifier,
            deviceUDID: deviceUDID,
            route: InstallRequest.Channel.tunnel.rawValue,
            stage: InstallOperationState.handingOff.rawValue,
            startedAt: startedAt,
            updatedAt: startedAt)
        try await checkpointStore.save(
            .init(
                jobID: jobID.uuidString,
                state: .interrupted,
                step: 4,
                title: "Recovered package",
                operation: operation))

        let queue = InstallQueue(
            pipeline: InstallPipeline(material: { _ in
                throw CancellationError()
            }),
            jobStore: jobStore,
            checkpointStore: checkpointStore)
        await queue.prepareForStartup()

        let wrongDevice = try await queue.confirmRecoveredDeviceInstall(
            operationID: jobID,
            deviceUDID: "another-device",
            bundleIdentifier: bundleIdentifier,
            version: "1.0")
        XCTAssertFalse(wrongDevice)
        let wrongBundle = try await queue.confirmRecoveredDeviceInstall(
            operationID: jobID,
            deviceUDID: deviceUDID,
            bundleIdentifier: "com.example.other",
            version: "1.0")
        XCTAssertFalse(wrongBundle)
        let interruptedState = await jobStore.state(of: jobID.uuidString)
        XCTAssertEqual(interruptedState, .interrupted)

        let confirmed = try await queue.confirmRecoveredDeviceInstall(
            operationID: jobID,
            deviceUDID: deviceUDID,
            bundleIdentifier: bundleIdentifier,
            version: "1.2")
        XCTAssertTrue(confirmed)
        let completedState = await jobStore.state(of: jobID.uuidString)
        XCTAssertEqual(completedState, .completed)
        let repeatedConfirmation = try await queue.confirmRecoveredDeviceInstall(
            operationID: jobID,
            deviceUDID: deviceUDID,
            bundleIdentifier: bundleIdentifier,
            version: "1.2")
        XCTAssertTrue(repeatedConfirmation)

        let checkpoints = try await checkpointStore.all()
        let checkpoint = try XCTUnwrap(
            checkpoints.first(where: { $0.jobID == jobID.uuidString }))
        XCTAssertEqual(checkpoint.state, .completed)
        XCTAssertEqual(
            checkpoint.operation?.stage,
            InstallOperationState.deviceReported.rawValue)
        XCTAssertEqual(checkpoint.operation?.deviceReportedVersion, "1.2")
    }
}
