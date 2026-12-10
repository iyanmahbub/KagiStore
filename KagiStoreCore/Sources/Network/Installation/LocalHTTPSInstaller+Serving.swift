// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import KagiStoreArchives
@preconcurrency import Network
import Security
import Storage

extension LocalHTTPSInstaller {
    func handleListenerState(_ listenerState: NWListener.State) {
        switch listenerState {
        case .ready:
            guard let port = listener?.port?.rawValue,
                  let continuation = startupContinuation else { return }
            startupContinuation = nil
            continuation.resume(returning: port)
        case .failed(let error):
            startupContinuation?.resume(throwing: error)
            startupContinuation = nil
            publish(.failed(error.localizedDescription))
        case .cancelled:
            if let continuation = startupContinuation {
                startupContinuation = nil
                continuation.resume(
                    throwing: KagiError.unavailable("The local HTTPS listener was cancelled.")
                )
            }
        default:
            break
        }
    }

    func serve(_ connection: NWConnection) async {
        connection.start(queue: queue)
        defer { connection.cancel() }
        do {
            let requestData = try await receiveRequest(connection)
            try await serveRequest(requestData, over: connection)
        } catch {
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

    func serveRequest(_ requestData: Data, over connection: NWConnection) async throws {
        guard let requestLine = String(data: requestData, encoding: .utf8)?
            .components(separatedBy: "\r\n").first else {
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
        switch path {
        case "/manifest.plist":
            try await serveManifest(over: connection)
        case "/app.ipa":
            try await serveIPA(over: connection)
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

    func serveIPA(over connection: NWConnection) async throws {
        publish(.ipaRequested)
        guard let ipaURL else {
            try await sendNotFound(over: connection)
            return
        }
        let attributes = try fileManager.attributesOfItem(atPath: ipaURL.path)
        let contentLength = (attributes[.size] as? NSNumber)?.intValue ?? 0
        await DiagnosticLogger.shared.record(
            domain: .files,
            operation: "local-install-package-transfer",
            stage: "started",
            severity: .info,
            humanSummary: "Serving the signed package over the local TLS connection.",
            state: ["byteCount": String(contentLength)]
        )
        try await sendHeaders(
            status: 200,
            contentType: "application/octet-stream",
            contentLength: contentLength,
            over: connection
        )
        let transferredBytes = try await transferIPA(
            at: ipaURL,
            contentLength: contentLength,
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
        over connection: NWConnection
    ) async throws -> Int {
        let handle = try FileHandle(forReadingFrom: ipaURL)
        defer { try? handle.close() }
        var transferredBytes = 0
        var nextProgressReport = 1_048_576
        while let chunk = try handle.read(upToCount: 64 * 1024), !chunk.isEmpty {
            try await sendData(chunk, over: connection)
            transferredBytes += chunk.count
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
