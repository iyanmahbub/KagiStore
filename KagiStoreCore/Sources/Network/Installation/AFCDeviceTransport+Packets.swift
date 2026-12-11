// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import Storage

extension AFCDeviceTransport {
    func openRemoteFile(at path: String, over afc: LockdownConnection) async throws -> UInt64 {
        var payload = AFCPacketCodec.littleEndian(4) // AFC_FOPEN_WR: read/write, create, and truncate
        payload.append(AFCPacketCodec.nullTerminatedString(path))
        let response = try await sendAFC(.fileOpen, payload: payload, over: afc)
        guard response.operation == AFCPacketOperation.fileOpenResponse.rawValue,
              response.payload.count >= MemoryLayout<UInt64>.size else {
            throw LockdownCodec.LockdownError.malformedMessage
        }
        return response.payload.prefix(8).withUnsafeBytes { $0.loadUnaligned(as: UInt64.self).littleEndian }
    }

    func write(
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

    func closeRemoteFile(_ handle: UInt64, over afc: LockdownConnection) async throws {
        let response = try await sendAFC(
            .fileClose,
            payload: AFCPacketCodec.littleEndian(handle),
            over: afc
        )
        try validateAFCStatus(response, operation: "FileClose")
    }

    func sendAFC(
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

    func validateAFCStatus(_ response: AFCPacket, operation: String) throws {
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
