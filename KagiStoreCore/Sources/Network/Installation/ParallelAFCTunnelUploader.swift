// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation

/// Writes disjoint byte ranges through independent AFC streams and handles.
enum ParallelAFCTunnelUploader {
    static func upload(
        localURL: URL,
        fileSize: Int,
        remotePath: String,
        connections: [LockdownConnection],
        firstPacketNumber: UInt64
    ) async throws -> UInt64 {
        guard connections.count == 4, fileSize > 0 else {
            throw KagiError.invalidInput("Parallel tunnel upload requires four independent AFC connections.")
        }
        let lanes = connections.enumerated().map { index, connection in
            AFCUploadLane(connection: connection, packetNumber: index == 0 ? firstPacketNumber : 0)
        }
        try await lanes[0].open(remotePath: remotePath, truncating: true)
        for lane in lanes.dropFirst() {
            try await lane.open(remotePath: remotePath, truncating: false)
        }
        try await withThrowingTaskGroup(of: Void.self) { group in
            for index in lanes.indices {
                let start = fileSize * index / lanes.count
                let end = fileSize * (index + 1) / lanes.count
                group.addTask {
                    try await lanes[index].write(
                        localURL: localURL,
                        offset: start,
                        length: end - start
                    )
                }
            }
            try await group.waitForAll()
        }
        for lane in lanes { try await lane.close() }
        return await lanes[0].nextPacketNumber
    }
}

private actor AFCUploadLane {
    private let connection: LockdownConnection
    private var packetNumber: UInt64 = 0
    private var fileHandle: UInt64?

    init(connection: LockdownConnection, packetNumber: UInt64) {
        self.connection = connection
        self.packetNumber = packetNumber
    }

    var nextPacketNumber: UInt64 { packetNumber }

    func open(remotePath: String, truncating: Bool) async throws {
        var payload = AFCPacketCodec.littleEndian(truncating ? 4 : 2)
        payload.append(AFCPacketCodec.nullTerminatedString(remotePath))
        let response = try await send(.fileOpen, payload: payload)
        guard response.operation == AFCPacketOperation.fileOpenResponse.rawValue,
              response.payload.count >= MemoryLayout<UInt64>.size else {
            throw LockdownCodec.LockdownError.malformedMessage
        }
        fileHandle = response.payload.prefix(8)
            .withUnsafeBytes { $0.loadUnaligned(as: UInt64.self).littleEndian }
    }

    func write(localURL: URL, offset: Int, length: Int) async throws {
        guard let fileHandle, length >= 0,
              let input = try? FileHandle(forReadingFrom: localURL) else {
            throw KagiError.invalidInput("Could not open a parallel tunnel upload lane.")
        }
        defer { try? input.close() }
        try input.seek(toOffset: UInt64(offset))
        var seekPayload = AFCPacketCodec.littleEndian(fileHandle)
        seekPayload.append(AFCPacketCodec.littleEndian(0))
        seekPayload.append(AFCPacketCodec.littleEndian(UInt64(offset)))
        try validateStatus(try await send(.fileSeek, payload: seekPayload), operation: "FileSeek")

        var remaining = length
        while remaining > 0 {
            guard let chunk = try input.read(upToCount: min(1 * 1_024 * 1_024, remaining)), !chunk.isEmpty else {
                throw LockdownCodec.LockdownError.connectionClosed
            }
            var payload = AFCPacketCodec.littleEndian(fileHandle)
            payload.append(chunk)
            try validateStatus(try await send(.fileWrite, payload: payload), operation: "FileWrite")
            remaining -= chunk.count
        }
    }

    func close() async throws {
        guard let fileHandle else { return }
        try validateStatus(
            try await send(.fileClose, payload: AFCPacketCodec.littleEndian(fileHandle)),
            operation: "FileClose"
        )
        self.fileHandle = nil
    }

    private func send(_ operation: AFCPacketOperation, payload: Data) async throws -> AFCPacket {
        let number = packetNumber
        packetNumber &+= 1
        let packet = AFCPacket(packetNumber: number, operation: operation.rawValue, payload: payload)
        try await connection.sendRaw(AFCPacketCodec.encode(packet))
        let header = try await connection.receiveRaw(count: AFCPacketCodec.headerLength)
        let packetLength = try AFCPacketCodec.packetLength(inHeader: header)
        var response = header
        response.append(try await connection.receiveRaw(count: packetLength - AFCPacketCodec.headerLength))
        let decoded = try AFCPacketCodec.decode(response)
        guard decoded.packetNumber == number else { throw LockdownCodec.LockdownError.malformedMessage }
        return decoded
    }

    private func validateStatus(_ response: AFCPacket, operation: String) throws {
        guard response.operation == AFCPacketOperation.status.rawValue,
              response.payload.count >= MemoryLayout<UInt64>.size else {
            throw LockdownCodec.LockdownError.malformedMessage
        }
        let status = response.payload.prefix(8)
            .withUnsafeBytes { $0.loadUnaligned(as: UInt64.self).littleEndian }
        guard status == 0 else {
            throw LockdownCodec.LockdownError.deviceError("AFC \(operation) failed with status \(status).")
        }
    }
}
