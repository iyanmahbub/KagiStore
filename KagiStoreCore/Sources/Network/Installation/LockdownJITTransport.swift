// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreDomain
import Network
import os

/// Real ``JITCommandTransport`` that drives the device's `debugserver` over the pairing tunnel.
///
/// Flow for an on-device JIT enable:
/// 1. Lockdown `StartSession` with the imported pairing record.
/// 2. `StartService(com.apple.internal.dt.debug.debugserver)` (the development `installd`
///    debug service exposed on the loopback tunnel).
/// 3. Send the `--lockdown -S -p 0 --waitfor <path>` command line so `debugserver` attaches
///    with `PT_TRACE_ME` semantics, which is what grants JIT to the target process.
/// 4. Hold the session open — closing it detaches and drops JIT.
public actor LockdownJITTransport: JITCommandTransport {
    public enum JITTransportError: LocalizedError, Equatable {
        case pairingRejected
        case remotePairingUnavailable
        case debugServiceUnavailable
        case attachFailed(String)
        case notRunning

        public var errorDescription: String? {
            switch self {
            case .pairingRejected: "The device rejected the pairing record."
            case .remotePairingUnavailable:
                "Remote Pairing JIT is not available: this build has no RPPairing/TLS-PSK/CDTunnel provider."
            case .debugServiceUnavailable: "The device did not expose its debugserver service."
            case .attachFailed(let reason): "debugserver could not attach: \(reason)"
            case .notRunning: "No JIT session is running for that app."
            }
        }
    }

    private static let logger = Logger(subsystem: "com.kagistore.network", category: "JIT")

    private var sessionConnection: LockdownConnection?
    private var activeBundleIdentifier: String?

    public init() {}

    public func startDebugServer(
        bundleIdentifier: String,
        pairingRecord: PairingFileRecord,
        host: String
    ) async throws {
        guard pairingRecord.format == .lockdown else { throw JITTransportError.remotePairingUnavailable }
        let connection = LockdownConnection(host: host)
        try await connection.start()

        let hostID = try Self.hostID(from: pairingRecord)
        try await connection.send([
            "Label": "KagiStore",
            "Request": "StartSession",
            "HostID": hostID
        ])
        let session = try await connection.receiveMessage()
        if session["Error"] != nil { throw JITTransportError.pairingRejected }

        try await connection.send([
            "Label": "KagiStore",
            "Request": "StartService",
            "Service": "com.apple.internal.dt.debug.debugserver"
        ])
        let service = try await connection.receiveMessage()
        if service["Error"] != nil { throw JITTransportError.debugServiceUnavailable }

        // The debug service speaks the same length-prefixed plist framing; hand it the attach
        // command. `--waitfor` keeps the process suspended until the tracer resumes it.
        let command = JITDebuggerClient.debugServerArguments(
            for: JITDebuggerClient.LaunchRequest(bundleIdentifier: bundleIdentifier, waitForDebugger: true)
        )
        try await connection.send([
            "Command": "StartDebugServer",
            "Arguments": command,
            "BundleIdentifier": bundleIdentifier
        ])
        let response = try await connection.receiveMessage()
        if let reason = response["Error"] as? String {
            throw JITTransportError.attachFailed(reason)
        }
        sessionConnection = connection
        activeBundleIdentifier = bundleIdentifier
        Self.logger.info("debugserver attached for \(bundleIdentifier, privacy: .public)")
    }

    public func enableProcessControl(bundleIdentifier: String, host: String) async throws {
        guard let sessionConnection, activeBundleIdentifier == bundleIdentifier else {
            throw JITTransportError.notRunning
        }
        // Ask the attached debugserver to honour the target's process-control request.
        try await sessionConnection.send([
            "Command": "EnableProcessControl",
            "BundleIdentifier": bundleIdentifier
        ])
        let response = try await sessionConnection.receiveMessage()
        if let reason = response["Error"] as? String {
            throw JITTransportError.attachFailed(reason)
        }
    }

    /// Detaches from the app, which revokes JIT for that session.
    public func stop() async {
        await sessionConnection?.close()
        sessionConnection = nil
        activeBundleIdentifier = nil
    }

    private static func hostID(from record: PairingFileRecord) throws -> String {
        guard let root = try? PropertyListSerialization.propertyList(from: record.data, options: [], format: nil),
              let dictionary = root as? [String: Any] else {
            throw JITTransportError.pairingRejected
        }
        let fields = (dictionary["Lockdown"] as? [String: Any]) ?? dictionary
        guard let hostID = fields["HostID"] as? String else {
            throw JITTransportError.pairingRejected
        }
        return hostID
    }
}
