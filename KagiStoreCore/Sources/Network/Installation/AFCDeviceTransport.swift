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
    private var tlsCredentials: LockdownTLSCredentials?
    private var afcPacketNumber: UInt64 = 0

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
        let record = try LockdownTLSCredentials.validated(from: pairingRecord)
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
        tlsCredentials = record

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
        guard localURL.isFileURL,
              let fileSize = (try? localURL.resourceValues(forKeys: [.fileSizeKey]))?.fileSize,
              fileSize >= 0,
              let input = try? FileHandle(forReadingFrom: localURL) else {
            throw KagiError.invalidInput("The IPA could not be read from disk.")
        }
        defer { try? input.close() }
        let handle = try await openRemoteFile(at: remotePath, over: afc)
        await DiagnosticLogger.shared.record(
            domain: .games,
            operation: "device-tunnel-upload",
            stage: "started",
            severity: .info,
            humanSummary: "Transferring the archive through the authorized device tunnel.",
            state: ["byteCount": String(fileSize)]
        )
        try await write(input, fileSize: fileSize, to: handle, over: afc)
        try await closeRemoteFile(handle, over: afc)
        await DiagnosticLogger.shared.record(
            domain: .games,
            operation: "device-tunnel-upload",
            stage: "completed",
            severity: .info,
            humanSummary: "Device tunnel archive transfer completed.",
            state: ["bytesTransferred": String(fileSize)]
        )
    }

    public func makeDirectory(at path: String) async throws {
        guard let afc else { throw LockdownCodec.LockdownError.serviceUnavailable("AFC") }
        let response = try await sendAFC(
            .makeDirectory,
            payload: AFCPacketCodec.nullTerminatedString(path),
            over: afc
        )
        try validateAFCStatus(response, operation: "MakeDir")
    }

    public func readDirectory(at path: String) async throws -> [String] {
        guard let afc else { throw LockdownCodec.LockdownError.serviceUnavailable("AFC") }
        let response = try await sendAFC(
            .readDirectory,
            payload: AFCPacketCodec.nullTerminatedString(path),
            over: afc
        )
        guard response.operation == AFCPacketOperation.data.rawValue else {
            throw LockdownCodec.LockdownError.malformedMessage
        }
        return response.payload.split(separator: 0).compactMap { String(data: Data($0), encoding: .utf8) }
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
        let response = try await sendAFC(
            .removePath,
            payload: AFCPacketCodec.nullTerminatedString(remotePath),
            over: afc
        )
        try validateAFCStatus(response, operation: "RemovePath")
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
        tlsCredentials = nil
        afcPacketNumber = 0
    }

    // MARK: - Private

    /// Starts a Lockdown service and upgrades its socket when `EnableServiceSSL` is set.
    private func startService(
        named name: String,
        over connection: LockdownConnection
    ) async throws -> LockdownConnection {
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
        let requiresSSL = LockdownCodec.serviceRequiresSSL(response["EnableServiceSSL"])
        let serviceConnection: LockdownConnection
        if requiresSSL {
            guard let tlsCredentials else { throw LockdownCodec.LockdownError.notPaired }
            serviceConnection = try LockdownConnection(
                host: deviceHost,
                port: port,
                tlsCredentials: tlsCredentials
            )
        } else {
            serviceConnection = LockdownConnection(host: deviceHost, port: port)
        }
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

    private func startSession(
        on connection: LockdownConnection,
        record: LockdownTLSCredentials
    ) async throws -> String {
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
        var payload = AFCPacketCodec.littleEndian(4) // AFC_FOPEN_WR: read/write, create, and truncate
        payload.append(AFCPacketCodec.nullTerminatedString(path))
        let response = try await sendAFC(.fileOpen, payload: payload, over: afc)
        guard response.operation == AFCPacketOperation.fileOpenResponse.rawValue,
              response.payload.count >= MemoryLayout<UInt64>.size else {
            throw LockdownCodec.LockdownError.malformedMessage
        }
        return response.payload.prefix(8).withUnsafeBytes { $0.loadUnaligned(as: UInt64.self).littleEndian }
    }

    private func write(
        _ input: FileHandle,
        fileSize: Int,
        to handle: UInt64,
        over afc: LockdownConnection
    ) async throws {
        let chunkSize = 1 * 1_024 * 1_024
        var transferred = 0
        while transferred < fileSize {
            guard let chunk = try input.read(upToCount: min(chunkSize, fileSize - transferred)), !chunk.isEmpty else {
                throw LockdownCodec.LockdownError.connectionClosed
            }
            var payload = AFCPacketCodec.littleEndian(handle)
            payload.append(chunk)
            let response = try await sendAFC(.fileWrite, payload: payload, over: afc)
            try validateAFCStatus(response, operation: "FileWrite")
            transferred += chunk.count
            await DiagnosticLogger.shared.record(
                domain: .games,
                operation: "device-tunnel-upload",
                stage: "progress",
                severity: .trace,
                humanSummary: "Device tunnel archive transfer is progressing.",
                state: ["bytesTransferred": String(transferred), "byteCount": String(fileSize)]
            )
        }
    }

    private func closeRemoteFile(_ handle: UInt64, over afc: LockdownConnection) async throws {
        let response = try await sendAFC(
            .fileClose,
            payload: AFCPacketCodec.littleEndian(handle),
            over: afc
        )
        try validateAFCStatus(response, operation: "FileClose")
    }

    private func sendAFC(
        _ operation: AFCPacketOperation,
        payload: Data,
        over connection: LockdownConnection
    ) async throws -> AFCPacket {
        let packetNumber = afcPacketNumber
        afcPacketNumber &+= 1
        let packet = AFCPacket(packetNumber: packetNumber, operation: operation.rawValue, payload: payload)
        try await connection.sendRaw(AFCPacketCodec.encode(packet))
        let header = try await connection.receiveRaw(count: AFCPacketCodec.headerLength)
        let packetLength = try AFCPacketCodec.packetLength(inHeader: header)
        let body = try await connection.receiveRaw(count: packetLength - AFCPacketCodec.headerLength)
        var response = header
        response.append(body)
        let decoded = try AFCPacketCodec.decode(response)
        guard decoded.packetNumber == packetNumber else {
            throw LockdownCodec.LockdownError.malformedMessage
        }
        return decoded
    }

    private func validateAFCStatus(_ response: AFCPacket, operation: String) throws {
        guard response.operation == AFCPacketOperation.status.rawValue,
              response.payload.count >= MemoryLayout<UInt64>.size else {
            throw LockdownCodec.LockdownError.malformedMessage
        }
        let status = response.payload.prefix(8).withUnsafeBytes { $0.loadUnaligned(as: UInt64.self).littleEndian }
        guard status == 0 else {
            throw LockdownCodec.LockdownError.deviceError("AFC \(operation) failed with status \(status).")
        }
    }

}
