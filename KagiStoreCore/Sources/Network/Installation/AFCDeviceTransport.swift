// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import Storage

/// Concrete pairing transport for archive staging, installation, and profile renewal.
///
/// Classic records use Lockdown sessions. Remote records use pair verification, an encrypted
/// device tunnel, Remote Service Discovery, and independent service connections.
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
    var afc: LockdownConnection?
    private var parallelAFCs: [LockdownConnection] = []
    private var installation: LockdownConnection?
    private var misagent: LockdownConnection?
    private var sessionID: String = ""
    private var tlsCredentials: LockdownTLSCredentials?
    private var remoteSession: RemotePairingDeviceSession?
    var afcPacketNumber: UInt64 = 0

    public init() {}

    // MARK: - AFCTunnelTransport

    public func connect(host: String, pairingRecord: PairingFileRecord) async throws {
        let osVersion = pairingRecord.deviceMetadata?.operatingSystemVersion
        let mode = try PairingTransportSelector.select(for: pairingRecord, targetOSVersion: osVersion)
        await DiagnosticLogger.shared.record(
            domain: .games,
            operation: "device-tunnel-connect",
            stage: "transport-selected",
            severity: .info,
            humanSummary: "Opening the authorized device session.",
            state: ["host": host, "transport": mode.rawValue, "targetOS": osVersion ?? "unknown"]
        )

        switch mode {
        case .classicLockdown:
            let credentials = try LockdownTLSCredentials.validated(from: pairingRecord)
            let connection = LockdownConnection(host: host)
            var openedAFC: LockdownConnection?
            do {
                try await connection.start()
                try await validateLockdownService(connection, hostID: credentials.hostID)
                let activeSessionID = try await startSession(on: connection, record: credentials)
                let afcService = try await startService(named: "com.apple.afc", over: connection)
                openedAFC = afcService
                let installationService = try await startService(
                    named: "com.apple.mobile.installation_proxy",
                    over: connection
                )
                sessionID = activeSessionID
                tlsCredentials = credentials
                afc = afcService
                installation = installationService
                self.connection = connection
            } catch {
                await openedAFC?.close()
                await connection.close()
                throw error
            }
        case .remotePairing:
            let session = try await RemotePairingDeviceSession.connect(
                host: host,
                record: pairingRecord,
                targetOSVersion: osVersion
            )
            var openedAFCs: [LockdownConnection] = []
            do {
                let afcService = try await session.openService(named: "com.apple.afc.shim.remote")
                openedAFCs.append(afcService)
                for _ in 1..<4 {
                    guard let additionalAFC = try? await session.openService(named: "com.apple.afc.shim.remote") else {
                        break
                    }
                    openedAFCs.append(additionalAFC)
                }
                let installationService = try await session.openService(
                    named: "com.apple.mobile.installation_proxy.shim.remote"
                )
                remoteSession = session
                afc = afcService
                parallelAFCs = openedAFCs
                installation = installationService
            } catch {
                for service in openedAFCs { await service.close() }
                await session.close()
                throw error
            }
        }

        await DiagnosticLogger.shared.record(
            domain: .games,
            operation: "device-tunnel-connect",
            stage: "services-ready",
            severity: .info,
            humanSummary: "Authorized transfer and installation services are ready.",
            state: ["transport": mode.rawValue]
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
        if parallelAFCs.count == 4, fileSize >= 16 * 1_024 * 1_024 {
            afcPacketNumber = try await ParallelAFCTunnelUploader.upload(
                localURL: localURL,
                fileSize: fileSize,
                remotePath: remotePath,
                connections: parallelAFCs,
                firstPacketNumber: afcPacketNumber
            )
            await DiagnosticLogger.shared.record(
                domain: .games,
                operation: "device-tunnel-upload",
                stage: "completed",
                severity: .info,
                humanSummary: "Large archive transfer completed over four independent tunnel connections.",
                state: ["bytesTransferred": String(fileSize), "connectionCount": "4"]
            )
            return
        }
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
        guard connection != nil || remoteSession != nil else {
            throw LockdownCodec.LockdownError.serviceUnavailable("Pairing session")
        }
        if misagent == nil {
            if let remoteSession {
                misagent = try await remoteSession.openService(named: "com.apple.misagent.shim.remote")
            } else if let connection {
                misagent = try await startService(named: "com.apple.misagent", over: connection)
            }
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
        if parallelAFCs.isEmpty {
            await afc?.close()
        } else {
            for service in parallelAFCs { await service.close() }
        }
        await installation?.close()
        await misagent?.close()
        await connection?.close()
        await remoteSession?.close()
        remoteSession = nil
        afc = nil
        parallelAFCs = []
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

}
