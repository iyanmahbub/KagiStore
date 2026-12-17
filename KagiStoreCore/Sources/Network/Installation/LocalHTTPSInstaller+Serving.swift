// Copyright (c) KagiStore. All rights reserved.

import Darwin
import Foundation
import KagiFoundation
import KagiStoreArchives
import KagiStoreMachO
@preconcurrency import Network
import Security
import Storage

extension LocalHTTPSInstaller {
    func handleListenerState(
        _ listenerState: NWListener.State,
        listener expectedListener: NWListener,
        startupGate: LocalListenerStartupGate
    ) async {
        guard listener === expectedListener else { return }
        switch listenerState {
        case .ready:
            await startupGate.listenerBecameReady(port: expectedListener.port?.rawValue)
        case .failed(let error):
            await startupGate.listenerFailed(error.localizedDescription)
            publish(.failed(error.localizedDescription))
        case .cancelled:
            await startupGate.listenerWasCancelled()
        default:
            break
        }
    }

    func serve(
        _ connection: NWConnection,
        sessionID: UUID,
        cancellation: OneShotConnectionCancellation
    ) async {
        guard activeSessionID == sessionID, listener != nil,
              connectionRegistry.contains(connection, sessionID: sessionID) else {
            connectionWasReleased(connection)
            cancellation.forceCancel()
            return
        }
        let connectionID = ObjectIdentifier(connection)
        connections.append(connection)
        connectionCancellations[connectionID] = cancellation
        connection.start(queue: queue)
        defer { releaseConnection(connection, sessionID: sessionID, cancellation: cancellation) }
        do {
            while activeSessionID == sessionID, !Task.isCancelled {
                let requestData = try await receiveRequest(
                    connection,
                    cancellation: cancellation,
                    sessionID: sessionID
                )
                try await serveRequest(requestData, over: connection)
            }
        } catch {
            releaseConnection(connection, sessionID: sessionID, cancellation: cancellation)
            if Task.isCancelled || isClientDisconnect(error) { return }
            let nsError = error as NSError
            await DiagnosticLogger.shared.record(
                domain: .files,
                operation: "local-install-transport",
                stage: "request-failed",
                severity: .warning,
                errorCode: "\(nsError.domain):\(nsError.code)",
                humanSummary: "Local installation request could not be served.",
                technicalDetail: error.localizedDescription
            )
            publish(.failed(error.localizedDescription))
        }
    }

    /// Completes actor-side bookkeeping after a timer has already atomically removed and
    /// force-cancelled the registry entry.
    func connectionWasReleased(_ connection: NWConnection) {
        let identifier = ObjectIdentifier(connection)
        connectionCancellations[identifier] = nil
        connections.removeAll { $0 === connection }
    }

    /// Idempotent terminal path for EOF, Network.framework errors, and normal teardown.
    func releaseConnection(
        _ connection: NWConnection,
        sessionID: UUID,
        cancellation: OneShotConnectionCancellation
    ) {
        let entry = connectionRegistry.release(connection, sessionID: sessionID)
        entry?.deadline?.cancel()
        connectionWasReleased(connection)
        cancellation.forceCancel()
    }

    private func isClientDisconnect(_ error: any Error) -> Bool {
        if error is LocalHTTPSClientError { return true }
        if let networkError = error as? NWError,
           case .posix(let code) = networkError {
            return [.ECONNRESET, .EPIPE, .ECANCELED].contains(code)
        }
        let nsError = error as NSError
        return nsError.domain == NSPOSIXErrorDomain
            && [Int(ECONNRESET), Int(EPIPE), Int(ECANCELED)].contains(nsError.code)
    }

    func serveRequest(_ requestData: Data, over connection: NWConnection) async throws {
        guard let requestText = String(data: requestData, encoding: .utf8),
              let requestLine = requestText.components(separatedBy: "\r\n").first else {
            try await send(status: 400, contentType: "text/plain", body: Data("Bad request".utf8), over: connection)
            return
        }
        let fields = requestLine.split(separator: " ")
        guard fields.count >= 2, fields[0] == "GET" else {
            try await send(
                status: 405,
                contentType: "text/plain",
                body: Data("Method not allowed".utf8),
                over: connection
            )
            return
        }
        let path = String(fields[1]).split(separator: "?", maxSplits: 1).first.map(String.init) ?? "/"
        let requestHeaders = requestText
            .split(separator: "\n")
            .dropFirst()
            .compactMap { line -> (String, String)? in
                let parts = line.split(separator: ":", maxSplits: 1)
                guard parts.count == 2 else { return nil }
                return (String(parts[0]).trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                        String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines))
            }
        let rangeHeader = requestHeaders.first(where: { $0.0 == "range" })?.1
        switch path {
        case "/healthz":
            // A bounded, body-bearing probe lets a client verify the live listener separately
            // from TLS setup or package delivery; it is not an installation-success signal.
            try await send(status: 200, contentType: "text/plain", body: Data("ok\n".utf8), over: connection)
        case "/manifest.plist":
            try await serveManifest(over: connection)
        case "/app.ipa":
            try await serveIPA(over: connection, rangeHeader: rangeHeader)
        case "/icon.png":
            try await serveIcon(over: connection)
        default:
            try await sendNotFound(over: connection)
        }
    }

    func serveManifest(over connection: NWConnection) async throws {
        publish(.manifestRequested)
        guard let manifestData else {
            try await sendNotFound(over: connection)
            await DiagnosticLogger.shared.record(
                domain: .files,
                operation: "install-manifest",
                stage: "not-found",
                severity: .warning,
                errorCode: "404",
                humanSummary: "Local installation manifest was not available."
            )
            return
        }
        try await send(
            status: 200,
            contentType: "application/xml",
            body: manifestData,
            over: connection
        )
        await DiagnosticLogger.shared.record(
            domain: .files,
            operation: "install-manifest",
            stage: "served",
            severity: .info,
            humanSummary: "Installation manifest was served over TLS.",
            state: ["httpStatus": "200", "byteCount": String(manifestData.count)]
        )
    }

    func serveIPA(over connection: NWConnection, rangeHeader: String? = nil) async throws {
        publish(.ipaRequested)
        guard let ipaURL else {
            try await sendNotFound(over: connection)
            return
        }
        let attributes = try fileManager.attributesOfItem(atPath: ipaURL.path)
        let contentLength = (attributes[.size] as? NSNumber)?.intValue ?? 0
        let byteRange: Range<Int>
        let status: Int
        switch LocalHTTPByteRange.parse(rangeHeader, totalLength: contentLength) {
        case .absent:
            byteRange = 0..<contentLength
            status = 200
        case .range(let range):
            byteRange = range
            status = 206
        case .unsatisfiable:
            try await sendHeaders(
                status: 416,
                contentType: "text/plain",
                contentLength: 0,
                contentRange: "bytes */\(contentLength)",
                acceptRanges: true,
                over: connection
            )
            return
        }
        await DiagnosticLogger.shared.record(
            domain: .files,
            operation: "local-install-package-transfer",
            stage: "started",
            severity: .info,
            humanSummary: "Serving the signed package over the local TLS connection.",
            state: ["byteCount": String(byteRange.count), "httpStatus": String(status)]
        )
        try await sendHeaders(
            status: status,
            contentType: "application/octet-stream",
            contentLength: byteRange.count,
            contentRange: status == 206 ? "bytes \(byteRange.lowerBound)-\(byteRange.upperBound - 1)/\(contentLength)" : nil,
            acceptRanges: true,
            over: connection
        )
        let transferredBytes = try await transferIPA(
            at: ipaURL,
            contentLength: byteRange.count,
            offset: byteRange.lowerBound,
            over: connection
        )
        publish(.ipaServed)
        await DiagnosticLogger.shared.record(
            domain: .files,
            operation: "local-install-package-transfer",
            stage: "completed",
            severity: .info,
            humanSummary: "Local package transfer completed.",
            state: ["bytesTransferred": String(transferredBytes), "byteCount": String(contentLength)]
        )
    }

    private func transferIPA(
        at ipaURL: URL,
        contentLength: Int,
        offset: Int,
        over connection: NWConnection
    ) async throws -> Int {
        let handle = try FileHandle(forReadingFrom: ipaURL)
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(offset))
        var transferredBytes = 0
        var remainingBytes = contentLength
        var nextProgressReport = 1_048_576
        while remainingBytes > 0 {
            guard let chunk = try handle.read(upToCount: min(64 * 1024, remainingBytes)), !chunk.isEmpty else {
                throw KagiError.unavailable("The installation package changed during the HTTP transfer.")
            }
            try await sendData(chunk, over: connection)
            transferredBytes += chunk.count
            remainingBytes -= chunk.count
            if transferredBytes >= nextProgressReport {
                await DiagnosticLogger.shared.record(
                    domain: .files,
                    operation: "local-install-package-transfer",
                    stage: "progress",
                    severity: .trace,
                    humanSummary: "Local package transfer is progressing.",
                    state: [
                        "bytesTransferred": String(transferredBytes),
                        "byteCount": String(contentLength)
                    ]
                )
                nextProgressReport += 1_048_576
            }
        }
        return transferredBytes
    }

    func serveIcon(over connection: NWConnection) async throws {
        guard let iconURL else {
            try await sendNotFound(over: connection)
            return
        }
        try await send(
            status: 200,
            contentType: "image/png",
            body: Data(contentsOf: iconURL),
            over: connection
        )
    }

    func sendNotFound(over connection: NWConnection) async throws {
        try await send(
            status: 404,
            contentType: "text/plain",
            body: Data("Not found".utf8),
            over: connection
        )
    }
}
