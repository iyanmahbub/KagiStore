// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import Storage

/// Concrete ``AFCTunnelTransport`` backed by classic Lockdown pairing records.
///
/// This implementation does not negotiate the iOS Remote Pairing (RPPairing) control channel,
/// TLS-PSK, or CDTunnel. Remote Pairing records are rejected explicitly until a platform tunnel
/// provider is available; they are never treated as classic Lockdown credentials.
///
/// The tunnel lifecycle is: Lockdown `StartSession` → `StartService(AFC)` to stage the IPA at
/// `/PublicStaging` → `StartService(com.apple.mobile.installation_proxy)` and an
/// `Install` command. Lockdown grants service access to a *trusted* host, which is exactly what
/// the imported pairing record is for, so this runs against the loopback tunnel (`10.7.0.1`)
/// exposed by the on-device pairing agent rather than a public device API.
public final class AFCDeviceTransport: AFCTunnelTransport, @unchecked Sendable {
    /// Lockdown request keys used by the tunnel.
    private enum Key {
        static let hostID = "HostID"
        static let systemBUID = "SystemBUID"
        static let label = "Label"
        static let request = "Request"
        static let sessionID = "SessionID"
        static let serviceName = "Service"
    }

    private var connection: LockdownConnection?
    private var afc: LockdownConnection?
    private var installation: LockdownConnection?
    private var misagent: LockdownConnection?
    private var sessionID: String = ""

    public init() {}

    // MARK: - AFCTunnelTransport

    public func connect(host: String, pairingRecord: PairingFileRecord) async throws {
        await DiagnosticLogger.shared.record(
            domain: .games,
            operation: "device-tunnel-connect",
            stage: "socket-started",
            severity: .trace,
            humanSummary: "Opening the authorized device tunnel.",
            state: ["host": host, "port": "62078"]
        )
        let record = try Self.lockdownFields(from: pairingRecord)
        let connection = LockdownConnection(host: host)
        try await connection.start()
        await DiagnosticLogger.shared.record(
            domain: .games,
            operation: "device-tunnel-connect",
            stage: "socket-ready",
            severity: .info,
            humanSummary: "Device tunnel socket handshake completed.",
            state: ["host": host, "port": "62078"]
        )

        try await validateLockdownService(connection, hostID: record.hostID)
        sessionID = try await startSession(on: connection, record: record)

        afc = try await startService(named: "com.apple.afc", over: connection)
        installation = try await startService(named: "com.apple.mobile.installation_proxy", over: connection)
        self.connection = connection
        await DiagnosticLogger.shared.record(
            domain: .games,
            operation: "device-tunnel-connect",
            stage: "services-ready",
            severity: .info,
            humanSummary: "Authorized tunnel services are ready for transfer and installation."
        )
    }

    /// The tunnel is a strict request/response channel: a background ping would interleave
    /// with an in-progress `Install` exchange and corrupt the message stream. Liveness is
    /// therefore tracked by the TCP connection itself, and this is a deliberate no-op.
    public func startHeartbeat() async throws {}

    public func uploadIPA(from localURL: URL, to remotePath: String) async throws {
        guard let afc else { throw LockdownCodec.LockdownError.serviceUnavailable("AFC") }
        guard let payload = try? Data(contentsOf: localURL, options: .mappedIfSafe) else {
            throw KagiError.invalidInput("The IPA could not be read from disk.")
        }
        let handle = try await openRemoteFile(at: remotePath, over: afc)
        await DiagnosticLogger.shared.record(
            domain: .games,
            operation: "device-tunnel-upload",
            stage: "started",
            severity: .info,
            humanSummary: "Transferring the archive through the authorized device tunnel.",
            state: ["byteCount": String(payload.count)]
        )
        try await write(payload, to: handle, over: afc)
        try await closeRemoteFile(handle, over: afc)
        await DiagnosticLogger.shared.record(
            domain: .games,
            operation: "device-tunnel-upload",
            stage: "completed",
            severity: .info,
            humanSummary: "Device tunnel archive transfer completed.",
            state: ["bytesTransferred": String(payload.count)]
        )
    }

    public func install(remotePath: String, bundleIdentifier: String) async throws {
        await DiagnosticLogger.shared.record(
            domain: .games,
            operation: "device-tunnel-install",
            stage: "started",
            severity: .info,
            humanSummary: "Submitting the staged application for installation."
        )
        guard installation != nil else {
            throw LockdownCodec.LockdownError.serviceUnavailable("installation_proxy")
        }
        let response = try await sendInstallation([
            "Command": "Install",
            "PackagePath": remotePath,
            "ClientOptions": [
                "CFBundleIdentifier": bundleIdentifier,
                "IsUserInitiated": true
            ]
        ])
        if let error = response["Error"] as? String {
            throw LockdownCodec.LockdownError.deviceError(
                response["ErrorDescription"] as? String ?? "Install failed: \(error)"
            )
        }
        await DiagnosticLogger.shared.record(
            domain: .games,
            operation: "device-tunnel-install",
            stage: "completed",
            severity: .info,
            humanSummary: "Device accepted the installation request."
        )
    }

    public func removeItem(at remotePath: String) async throws {
        guard let afc else { return }
        try await afc.send(["Command": "FileRemovePath", "Path": remotePath])
        _ = try await afc.receiveMessage()
    }

    public func renewProvisioningProfile(bundleIdentifier: String, profileData: Data) async throws {
        guard !bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !profileData.isEmpty,
              profileData.count <= 32 * 1_024 * 1_024 else {
            throw KagiError.invalidInput("Profile renewal needs a bundle identifier and a profile up to 32 MiB.")
        }
        guard let connection else {
            throw LockdownCodec.LockdownError.serviceUnavailable("Lockdown")
        }
        if misagent == nil {
            misagent = try await startService(named: "com.apple.misagent", over: connection)
        }
        guard let misagent else {
            throw LockdownCodec.LockdownError.serviceUnavailable("misagent")
        }
        try await misagent.send([
            "MessageType": "Install",
            "Profile": profileData,
            "ProfileType": "Provisioning"
        ])
        let response = try await misagent.receiveMessage()
        if let error = response["Error"] as? String {
            throw LockdownCodec.LockdownError.deviceError("Profile renewal failed: \(error)")
        }
        let status = (response["Status"] as? NSNumber)?.intValue
            ?? (response["Status"] as? Int)
        guard status == 0 else {
            let statusDescription = status.map { String($0) } ?? "missing"
            throw LockdownCodec.LockdownError.deviceError(
                "The device rejected the replacement provisioning profile "
                    + "(misagent status \(statusDescription))."
            )
        }
    }

    public func disconnect() async {
        if let connection {
            _ = try? await connection.send([Key.request: "StopSession", Key.sessionID: sessionID])
        }
        await afc?.close()
        await installation?.close()
        await misagent?.close()
        await connection?.close()
        afc = nil
        installation = nil
        misagent = nil
        connection = nil
        sessionID = ""
    }

    // MARK: - Private

    /// Asks Lockdown for a service socket, then performs a plain `StartService` handshake on it.
    private func startService(named name: String,
                              over connection: LockdownConnection) async throws -> LockdownConnection {
        try await connection.send([
            Key.label: "KagiStore",
            Key.request: "StartService",
            Key.serviceName: name
        ])
        let response = try await connection.receiveMessage()
        if let error = response["Error"] as? String {
            throw LockdownCodec.LockdownError.serviceUnavailable("\(name) (\(error))")
        }
        guard let port = (response["Port"] as? NSNumber)?.uint16Value else {
            throw LockdownCodec.LockdownError.serviceUnavailable(name)
        }
        let deviceHost = (response["ServiceAddress"] as? String) ?? "10.7.0.1"
        let serviceConnection = LockdownConnection(host: deviceHost, port: port)
        try await serviceConnection.start()
        return serviceConnection
    }

    /// Sends an `installation_proxy` command and waits for its terminal `Complete`/`Error` status.
    private func sendInstallation(_ command: sending [String: Any]) async throws -> LockdownMessage {
        guard let installation else {
            throw LockdownCodec.LockdownError.serviceUnavailable("installation_proxy")
        }
        try await installation.send(command)
        while true {
            let message = try await installation.receiveMessage()
            if message["Error"] is String {
                return message // caller decides whether the error is fatal
            }
            if let status = message["Status"] as? String {
                if status == "Complete" { return message }
                // Installing profile / package progress messages are informational.
                continue
            }
            return message
        }
    }

    private struct LockdownFields {
        let hostID: String
        let systemBUID: String
    }

    private func validateLockdownService(_ connection: LockdownConnection, hostID: String) async throws {
        try await connection.send([
            Key.label: "KagiStore",
            Key.request: "QueryType",
            Key.hostID: hostID
        ])
        let response = try await connection.receiveMessage()
        guard (response["Type"] as? String) == "com.apple.mobile.lockdown" else {
            throw LockdownCodec.LockdownError.deviceError("The tunnel did not answer as a Lockdown service.")
        }
    }

    private func startSession(on connection: LockdownConnection, record: LockdownFields) async throws -> String {
        try await connection.send([
            Key.label: "KagiStore",
            Key.request: "StartSession",
            Key.hostID: record.hostID,
            Key.systemBUID: record.systemBUID
        ])
        let response = try await connection.receiveMessage()
        if let error = response["Error"] as? String {
            throw LockdownCodec.LockdownError.deviceError(error)
        }
        guard let id = response[Key.sessionID] as? String else {
            throw LockdownCodec.LockdownError.notPaired
        }
        return id
    }

    private func openRemoteFile(at path: String, over afc: LockdownConnection) async throws -> UInt64 {
        // AFC `FileOpen` flags: O_RDWR(2) | O_CREAT(0x200) | O_TRUNC(0x400) = 0x602.
        try await afc.send(["Command": "FileOpen", "Path": path, "Flags": 0x0602])
        let response = try await afc.receiveMessage()
        if let error = response["Error"] as? String {
            throw LockdownCodec.LockdownError.deviceError("AFC FileOpen failed: \(error)")
        }
        guard let handle = response["Handle"] as? UInt64 ?? (response["Handle"] as? NSNumber)?.uint64Value else {
            throw LockdownCodec.LockdownError.deviceError("AFC did not return a file handle.")
        }
        return handle
    }

    private func write(_ payload: Data, to handle: UInt64, over afc: LockdownConnection) async throws {
        let chunkSize = 1 * 1_024 * 1_024
        var offset = 0
        while offset < payload.count {
            let end = min(offset + chunkSize, payload.count)
            try await afc.send([
                "Command": "FileWrite",
                "Handle": handle,
                "Data": payload.subdata(in: offset..<end),
                "DataSize": UInt64(end - offset)
            ])
            let response = try await afc.receiveMessage()
            if let error = response["Error"] as? String {
                throw LockdownCodec.LockdownError.deviceError("AFC FileWrite failed: \(error)")
            }
            offset = end
            await DiagnosticLogger.shared.record(
                domain: .games,
                operation: "device-tunnel-upload",
                stage: "progress",
                severity: .trace,
                humanSummary: "Device tunnel archive transfer is progressing.",
                state: ["bytesTransferred": String(offset), "byteCount": String(payload.count)]
            )
        }
    }

    private func closeRemoteFile(_ handle: UInt64, over afc: LockdownConnection) async throws {
        try await afc.send(["Command": "FileClose", "Handle": handle])
        let response = try await afc.receiveMessage()
        if let error = response["Error"] as? String {
            throw LockdownCodec.LockdownError.deviceError("AFC FileClose failed: \(error)")
        }
    }

    private static func lockdownFields(from record: PairingFileRecord) throws -> LockdownFields {
        guard record.format == .lockdown else {
            throw LockdownCodec.LockdownError.unsupportedPairingFormat
        }
        guard let root = try? PropertyListSerialization.propertyList(from: record.data, options: [], format: nil),
              let dictionary = root as? [String: Any] else {
            throw LockdownCodec.LockdownError.notPaired
        }
        // Some exports nest the record under a `Lockdown`/`Pairing` key.
        let fields = (dictionary["Lockdown"] as? [String: Any])
            ?? (dictionary["Pairing"] as? [String: Any])
            ?? dictionary
        guard let hostID = fields["HostID"] as? String,
              let systemBUID = fields["SystemBUID"] as? String else {
            throw LockdownCodec.LockdownError.notPaired
        }
        return LockdownFields(hostID: hostID, systemBUID: systemBUID)
    }
}
