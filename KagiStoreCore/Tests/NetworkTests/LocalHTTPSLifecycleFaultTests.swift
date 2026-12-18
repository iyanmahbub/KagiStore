// Copyright (c) KagiStore. All rights reserved.

import Darwin
import Foundation
import KagiFoundation
import KagiStoreMachO
@preconcurrency import Network
import Security
import Signing
import XCTest
@testable import KagiStoreNetwork

/// Live loopback fault injection for request handling and listener lifecycle races.
@MainActor
final class LocalHTTPSLifecycleFaultTests: XCTestCase {
    func testIncompleteHeadersMayCompleteBeforeDeadline() async throws {
        let (root, ipaURL) = try makePackageFixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let installer = LocalHTTPSInstaller(clientIdleTimeout: .seconds(2))
        let session = try await start(installer, ipaURL: ipaURL)
        let connection = try await connect(to: session)
        defer { cancel(connection) }

        try await send("GET /healthz HTTP/1.1\r\nHost: localhost\r\n".utf8, over: connection)
        try await Task.sleep(for: .milliseconds(100))
        try await send("\r\n".utf8, over: connection)
        var response = Data()
        while !String(decoding: response, as: UTF8.self).contains("ok\n") {
            let chunk = try await receive(over: connection)
            response.append(chunk.data)
            if chunk.isComplete, !String(decoding: response, as: UTF8.self).contains("ok\n") {
                throw KagiError.unavailable("The local server closed before completing its response.")
            }
        }
        XCTAssertTrue(String(decoding: response, as: UTF8.self).contains("HTTP/1.1 200 OK"))
        XCTAssertTrue(String(decoding: response, as: UTF8.self).contains("ok\n"))
        await installer.stop()
    }

    func testIncompleteHeadersAreClosedAtConfiguredDeadline() async throws {
        let (root, ipaURL) = try makePackageFixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let installer = LocalHTTPSInstaller(clientIdleTimeout: .milliseconds(150))
        let session = try await start(installer, ipaURL: ipaURL)
        let connection = try await connect(to: session)
        defer { cancel(connection) }

        try await send("GET /healthz HTTP/1.1\r\nHost: localhost\r\n".utf8, over: connection)
        await waitForConnectionClose(connection)
        await waitForNoActiveConnections(installer)
        let directory = await installer.workDirectory
        XCTAssertNotNil(directory)
        XCTAssertTrue(FileManager.default.fileExists(atPath: try XCTUnwrap(directory).path))
        await installer.stop()
        XCTAssertFalse(FileManager.default.fileExists(atPath: try XCTUnwrap(directory).path))
    }

    func testClientDisconnectDuringHeaderReceptionReleasesConnection() async throws {
        writeFaultStep("test entered")
        let (root, ipaURL) = try makePackageFixture()
        defer { try? FileManager.default.removeItem(at: root) }
        writeFaultStep("fixture created")
        // Bound the test even if loopback TLS does not surface EOF after the partial headers.
        let installer = LocalHTTPSInstaller(clientIdleTimeout: .milliseconds(500))
        let session = try await start(installer, ipaURL: ipaURL)
        writeFaultStep("listener ready")
        let connection = try await connect(to: session)
        defer { cancel(connection) }
        writeFaultStep("client connected")

        try await send("GET /healthz HTTP/1.1\r\n".utf8, over: connection)
        writeFaultStep("partial headers sent")
        try await finishSending(over: connection)
        writeFaultStep("client half-closed")
        await waitForNoActiveConnections(installer)
        writeFaultStep("server released connection")

        let activeCount = await installer.connections.count
        XCTAssertEqual(activeCount, 0)
        await installer.stop()
        writeFaultStep("installer stopped")
    }

    func testDeadlineAndClientDisconnectRaceDoesNotLeakOrPoisonListener() async throws {
        let (root, ipaURL) = try makePackageFixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let installer = LocalHTTPSInstaller(clientIdleTimeout: .milliseconds(120))
        let session = try await start(installer, ipaURL: ipaURL)
        let interrupted = try await connect(to: session)
        try await send("GET /healthz HTTP/1.1\r\n".utf8, over: interrupted)
        try await Task.sleep(for: .milliseconds(110))
        cancel(interrupted)
        await waitForNoActiveConnections(installer)

        let healthy = try await connect(to: session)
        defer { cancel(healthy) }
        try await send("GET /healthz HTTP/1.1\r\nHost: localhost\r\n\r\n".utf8, over: healthy)
        var response = Data()
        while !String(decoding: response, as: UTF8.self).contains("ok\n") {
            let chunk = try await receive(over: healthy)
            response.append(chunk.data)
            if chunk.isComplete, !String(decoding: response, as: UTF8.self).contains("ok\n") {
                throw KagiError.unavailable("The local server closed before completing its response.")
            }
        }
        XCTAssertTrue(String(decoding: response, as: UTF8.self).contains("HTTP/1.1 200 OK"))
        await installer.stop()
    }

    func testStopWithConcurrentIncompleteRequestsCancelsClientsAndRemovesStagedAssets() async throws {
        let (root, ipaURL) = try makePackageFixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let installer = LocalHTTPSInstaller(clientIdleTimeout: .seconds(10))
        let session = try await start(installer, ipaURL: ipaURL)
        let first = try await connect(to: session)
        let second = try await connect(to: session)
        defer {
            cancel(first)
            cancel(second)
        }
        try await send("GET /healthz HTTP/1.1\r\n".utf8, over: first)
        try await send("GET /manifest.plist HTTP/1.1\r\n".utf8, over: second)
        let directoryValue = await installer.workDirectory
        let directory = try XCTUnwrap(directoryValue)

        await installer.stop()
        await waitForConnectionClose(first)
        await waitForConnectionClose(second)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
        let activeCount = await installer.connections.count
        XCTAssertEqual(activeCount, 0)
    }

    func testStoppedStartCannotLetStaleStartupTearDownNewSession() async throws {
        let (root, ipaURL) = try makePackageFixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let installer = LocalHTTPSInstaller(startupTimeout: .seconds(5))
        let firstStart = Task { try await self.start(installer, ipaURL: ipaURL) }
        await waitForPendingStartup(installer)

        await installer.stop()
        let secondSession = try await start(installer, ipaURL: ipaURL)
        do {
            _ = try await firstStart.value
            XCTFail("The stopped start must not return a live session")
        } catch {
            // Expected: cancellation from the first session's startup gate.
        }

        let state = await installer.currentState()
        XCTAssertEqual(state, .serving(
            manifestURL: secondSession.manifestURL,
            installationURL: secondSession.installationURL
        ))
        let activeListener = await installer.listener
        XCTAssertNotNil(activeListener)
        await installer.stop()
    }

    func testListenerBindFailureRemovesStagedDirectory() async throws {
        let (root, ipaURL) = try makePackageFixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let blocker = LocalHTTPSInstaller()
        let occupied = try await start(blocker, ipaURL: ipaURL)
        defer { Task { await blocker.stop() } }
        let conflicting = LocalHTTPSInstaller(startupTimeout: .seconds(2))

        do {
            _ = try await conflicting.start(
                ipaURL: ipaURL,
                metadata: metadata,
                advertisedHost: "127.0.0.1",
                port: UInt16(try XCTUnwrap(occupied.serverURL?.port)),
                customEntitlementsAvailable: true
            )
            XCTFail("A second listener cannot bind the occupied port")
        } catch {
            // Expected bind/startup failure.
        }
        let remainingDirectory = await conflicting.workDirectory
        let remainingListener = await conflicting.listener
        XCTAssertNil(remainingDirectory)
        XCTAssertNil(remainingListener)
        await blocker.stop()
    }

    private var connectionCancellations: [ObjectIdentifier: OneShotConnectionCancellation] = [:]

    private var metadata: LocalInstallManifestMetadata {
        LocalInstallManifestMetadata(bundleIdentifier: "org.example.fault", displayName: "Fault", version: "1")
    }

    private func makePackageFixture() throws -> (URL, URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("KagiStore-Local-HTTPS-Fault-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let ipaURL = root.appendingPathComponent("fault.ipa")
        try Data("synthetic transport fixture".utf8).write(to: ipaURL)
        return (root, ipaURL)
    }

    private func start(_ installer: LocalHTTPSInstaller, ipaURL: URL) async throws -> LocalInstallationSession {
        try await installer.start(
            ipaURL: ipaURL,
            metadata: metadata,
            advertisedHost: "127.0.0.1",
            customEntitlementsAvailable: true
        )
    }

    private func connect(to session: LocalInstallationSession) async throws -> NWConnection {
        let portValue = try XCTUnwrap(session.serverURL?.port)
        let port = try XCTUnwrap(NWEndpoint.Port(rawValue: UInt16(portValue)))
        let (connection, cancellation) = try await FaultTestNetworkClient.connect(to: port)
        connectionCancellations[ObjectIdentifier(connection)] = cancellation
        return connection
    }

    private func send(_ bytes: some Sequence<UInt8>, over connection: NWConnection) async throws {
        let data = Data(bytes)
        try await withConnectionCompletion(for: connection) { completion in
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                guard completion.install(continuation) else { return }
                completion.start {
                    FaultTestNetworkClient.send(data, over: connection, box: completion)
                }
            }
        }
    }

    private func finishSending(over connection: NWConnection) async throws {
        try await withConnectionCompletion(for: connection) { completion in
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                guard completion.install(continuation) else { return }
                completion.start {
                    FaultTestNetworkClient.finishSending(over: connection, box: completion)
                }
            }
        }
    }

    private func receive(over connection: NWConnection) async throws -> (data: Data, isComplete: Bool) {
        try await withConnectionCompletion(for: connection) { completion in
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<(data: Data, isComplete: Bool), any Error>) in
                guard completion.install(continuation) else { return }
                completion.start {
                    FaultTestNetworkClient.receive(from: connection, box: completion)
                }
            }
        }
    }

    private func withConnectionCompletion<Value: Sendable>(
        for connection: NWConnection,
        operation: (OneShotConnectionCompletion<Value>) async throws -> Value
    ) async throws -> Value {
        let cancellation = connectionCancellation(for: connection)
        let completion = OneShotConnectionCompletion<Value>(over: connection, cancellation: cancellation)
        return try await withTaskCancellationHandler {
            try await operation(completion)
        } onCancel: {
            completion.cancel(throwing: CancellationError())
        }
    }

    private func connectionCancellation(for connection: NWConnection) -> OneShotConnectionCancellation {
        let identifier = ObjectIdentifier(connection)
        if let cancellation = connectionCancellations[identifier] {
            return cancellation
        }
        let cancellation = OneShotConnectionCancellation(connection)
        connectionCancellations[identifier] = cancellation
        return cancellation
    }

    private func cancel(_ connection: NWConnection) {
        let cancellation = connectionCancellations.removeValue(forKey: ObjectIdentifier(connection))
            ?? OneShotConnectionCancellation(connection)
        cancellation.cancel()
    }

    private func waitForConnectionClose(_ connection: NWConnection) async {
        if case .cancelled = connection.state { return }
        if case .failed = connection.state { return }
        let closed = expectation(description: "TLS connection closed")
        let closeSignal = OneShotConnectionCloseExpectation(closed)
        FaultTestNetworkClient.observeClose(of: connection, signal: closeSignal)
        await fulfillment(of: [closed], timeout: 5)
    }

    private func waitForNoActiveConnections(_ installer: LocalHTTPSInstaller) async {
        for _ in 0..<100 {
            let count = await installer.connections.count
            if count == 0 { return }
            try? await Task.sleep(for: .milliseconds(20))
        }
        let remaining = await installer.connections.count
        XCTAssertEqual(remaining, 0, "Timed-out/disconnected request connection leaked")
    }

    private func waitForPendingStartup(_ installer: LocalHTTPSInstaller) async {
        for _ in 0..<250 {
            if let gate = await installer.startupGate, await gate.hasPendingWaiter() { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("The first startup did not reach its readiness wait")
    }
}

private enum FaultTestNetworkClient {
    nonisolated static func connect(
        to port: NWEndpoint.Port
    ) async throws -> (NWConnection, OneShotConnectionCancellation) {
        let tls = NWProtocolTLS.Options()
        sec_protocol_options_set_verify_block(
            tls.securityProtocolOptions,
            { _, _, complete in
                writeFaultStep("client trust verification callback")
                complete(true)
                writeFaultStep("client trust verification completed")
            },
            DispatchQueue.global()
        )
        let parameters = NWParameters(tls: tls, tcp: NWProtocolTCP.Options())
        let connection = NWConnection(host: "127.0.0.1", port: port, using: parameters)
        let cancellation = OneShotConnectionCancellation(connection)
        let completion = OneShotConnectionCompletion<Void>(over: connection, cancellation: cancellation)
        writeFaultStep("client completion prepared")

        let timeoutTask = Task {
            do {
                try await Task.sleep(for: .seconds(15))
                writeFaultStep("client readiness timeout fired")
                completion.cancel(throwing: KagiError.unavailable(
                    "Timed out waiting for test TLS connection readiness."
                ))
            } catch {
                // Connection readiness or task cancellation won the race.
            }
        }
        completion.installTimeoutTask(timeoutTask)

        do {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                    guard completion.install(continuation) else { return }
                    completion.start {
                        writeFaultStep("client start registration entered")
                        let stateHandler: @Sendable (NWConnection.State) -> Void =
                            FaultTestConnectionCallbacks.readiness(completion)
                        connection.stateUpdateHandler = stateHandler
                        connection.start(queue: DispatchQueue(label: "KagiStore-HTTPS-fault-client"))
                        writeFaultStep("client start call returned")
                    }
                    writeFaultStep("client continuation returned")
                }
            } onCancel: {
                completion.cancel(throwing: CancellationError())
            }
        } catch {
            cancellation.cancel()
            throw error
        }
        return (connection, cancellation)
    }

    nonisolated static func send(
        _ data: Data,
        over connection: NWConnection,
        box: OneShotConnectionCompletion<Void>
    ) {
        connection.send(content: data, completion: .contentProcessed { error in
            if let error { box.resume(throwing: error) }
            else { box.resume(returning: ()) }
        })
    }

    nonisolated static func finishSending(
        over connection: NWConnection,
        box: OneShotConnectionCompletion<Void>
    ) {
        connection.send(
            content: nil,
            contentContext: .finalMessage,
            isComplete: true,
            completion: .contentProcessed { error in
                if let error { box.resume(throwing: error) }
                else { box.resume(returning: ()) }
            }
        )
    }

    nonisolated static func observeClose(
        of connection: NWConnection,
        signal: OneShotConnectionCloseExpectation
    ) {
        connection.stateUpdateHandler = FaultTestConnectionCallbacks.closed(signal)
        switch connection.state {
        case .failed, .cancelled: signal.fulfillOnce()
        default: break
        }
    }

    nonisolated static func receive(
        from connection: NWConnection,
        box: OneShotConnectionCompletion<(data: Data, isComplete: Bool)>
    ) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8_192) { data, _, isComplete, error in
            if let error {
                box.resume(throwing: error)
            } else if let data, !data.isEmpty {
                box.resume(returning: (data: data, isComplete: isComplete))
            } else if isComplete {
                box.resume(throwing: KagiError.unavailable("The local server closed before replying."))
            } else {
                box.resume(throwing: KagiError.unavailable("The local server returned no response bytes."))
            }
        }
    }
}

private enum FaultTestConnectionCallbacks {
    nonisolated static func readiness(
        _ completionBox: OneShotConnectionCompletion<Void>
    ) -> @Sendable (NWConnection.State) -> Void {
        { state in
            writeFaultStep("client state update: \(state)")
            switch state {
            case .ready:
                completionBox.resume(returning: ())
            case .waiting(let error):
                writeFaultStep("client state waiting: \(error)")
                completionBox.resume(throwing: error)
            case .failed(let error):
                writeFaultStep("client state failed: \(error)")
                completionBox.resume(throwing: error)
            case .cancelled:
                completionBox.resume(throwing: CancellationError())
            default:
                break
            }
        }
    }

    nonisolated static func closed(
        _ signal: OneShotConnectionCloseExpectation
    ) -> @Sendable (NWConnection.State) -> Void {
        { state in
            switch state {
            case .failed, .cancelled:
                signal.fulfillOnce()
            default:
                break
            }
        }
    }
}

private final class OneShotConnectionCloseExpectation: @unchecked Sendable {
    private let expectation: XCTestExpectation
    private let gate = OneShotContinuationGate()

    init(_ expectation: XCTestExpectation) {
        self.expectation = expectation
    }

    nonisolated func fulfillOnce() {
        guard gate.claim() else { return }
        Task { @MainActor in
            self.expectation.fulfill()
        }
    }
}

private final class OneShotContinuationGate: @unchecked Sendable {
    private let lock = NSLock()
    private var hasClaimed = false

    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !hasClaimed else { return false }
        hasClaimed = true
        return true
    }
}

private func writeFaultStep(_ message: String) {
    let line = Data("[fault-test] step \(message)\n".utf8)
    _ = line.withUnsafeBytes { bytes in
        write(STDERR_FILENO, bytes.baseAddress, bytes.count)
    }
}
