// Copyright (c) KagiStore. All rights reserved.

import Foundation
import XCTest
@testable import KagiStoreNetwork

final class LocalListenerStartupGateTests: XCTestCase {
    func testDelayedReadinessCompletesWhenListenerBecomesReady() async throws {
        let gate = LocalListenerStartupGate(timeout: .seconds(1))
        let waiting = Task { try await gate.waitForPort() }
        await waitUntilWaiting(gate)
        try await Task.sleep(for: .milliseconds(20))
        await gate.listenerBecameReady(port: 43_217)
        let port = try await waiting.value
        XCTAssertEqual(port, 43_217)
    }

    func testListenerFailureUnblocksStartup() async {
        let gate = LocalListenerStartupGate(timeout: .seconds(1))
        let waiting = Task { try await gate.waitForPort() }
        await gate.listenerFailed("address already in use")
        do {
            _ = try await waiting.value
            XCTFail("Expected listener startup to fail")
        } catch {
            XCTAssertEqual(error as? LocalListenerStartupGate.Failure, .listenerFailed("address already in use"))
        }
    }

    func testCancellationUnblocksStartup() async {
        let gate = LocalListenerStartupGate(timeout: .seconds(1))
        let waiting = Task { try await gate.waitForPort() }
        await gate.listenerWasCancelled()
        do {
            _ = try await waiting.value
            XCTFail("Expected listener startup cancellation")
        } catch {
            XCTAssertEqual(error as? LocalListenerStartupGate.Failure, .cancelled)
        }
    }

    func testInvalidReadyEndpointDoesNotReportSuccess() async {
        let gate = LocalListenerStartupGate(timeout: .seconds(1))
        let waiting = Task { try await gate.waitForPort() }
        await gate.listenerBecameReady(port: nil)
        do {
            _ = try await waiting.value
            XCTFail("Expected missing listener port to fail")
        } catch {
            XCTAssertEqual(error as? LocalListenerStartupGate.Failure, .invalidPort)
        }
    }

    private func waitUntilWaiting(_ gate: LocalListenerStartupGate) async {
        for _ in 0..<100 {
            if await gate.hasPendingWaiter() { return }
            await Task.yield()
        }
        XCTFail("The startup gate did not begin waiting")
    }

    func testStartupDeadlineFailsAndIgnoresLateReadyEvent() async {
        let gate = LocalListenerStartupGate(timeout: .milliseconds(20))
        do {
            _ = try await gate.waitForPort()
            XCTFail("Expected listener startup timeout")
        } catch {
            XCTAssertEqual(error as? LocalListenerStartupGate.Failure, .timedOut)
        }
        await gate.listenerBecameReady(port: 43_217)
        do {
            _ = try await gate.waitForPort()
            XCTFail("A late ready event must not turn a timed-out start into success")
        } catch {
            XCTAssertEqual(error as? LocalListenerStartupGate.Failure, .timedOut)
        }
    }
}
