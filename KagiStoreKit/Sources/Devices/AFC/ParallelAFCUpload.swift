//
//  ParallelAFCUpload.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// A raw AFC byte stream with its own packet counter.
///
/// Four of these over four independent device connections are what makes a
/// parallel upload possible: AFC is a request/response protocol per stream, so
/// the lanes never interleave and no lock is needed — each lane owns a disjoint
/// range of the same remote file.
public protocol AFCStreamConnection: Sendable {
    /// Writes one framed packet.
    func send(_ data: Data) async throws
    /// Reads exactly `count` bytes.
    func receive(count: Int) async throws -> Data
}

/// How a package's bytes will be written to the device.
///
/// The split is chosen once, before any packet is sent, because the range is also
/// what an interrupted upload resumes against: a resumed lane re-opens the file
/// and seeks to its own start, so the plan has to be stable for the whole write.
public struct ParallelAFCUploadPlan: Equatable, Sendable {
    /// The most lanes the tunnel offers.
    public static let maximumLanes = 4
    /// Below this, one lane wins: opening four AFC files costs more than the write.
    public static let parallelThreshold = 8 * 1_024 * 1_024

    /// One contiguous slice of the file.
    public struct Lane: Equatable, Sendable {
        public let index: Int
        public let offset: Int
        public let length: Int
        public init(index: Int, offset: Int, length: Int) {
            self.index = index
            self.offset = offset
            self.length = length
        }
    }

    public let fileSize: Int
    public let lanes: [Lane]

    public var isParallel: Bool { lanes.count > 1 }

    /// Builds the plan: four lanes for a large file, one for a small one, and
    /// never a lane with no bytes to write.
    ///
    /// - Parameters:
    ///   - fileSize: the package's exact size in bytes.
    ///   - availableConnections: how many independent AFC streams the tunnel
    ///     negotiated. Fewer than four degrades to what is available; zero is a
    ///     refusal, because a plan with no lanes would report a copy that never ran.
    public init(fileSize: Int, availableConnections: Int) throws {
        guard fileSize > 0 else {
            throw AFCError.invalidPlan("An AFC upload needs a file with at least one byte.")
        }
        guard availableConnections > 0 else {
            throw AFCError.invalidPlan("An AFC upload needs at least one connection.")
        }
        self.fileSize = fileSize
        let wanted =
            fileSize >= Self.parallelThreshold
            ? min(Self.maximumLanes, availableConnections)
            : 1
        let laneCount = max(1, min(wanted, fileSize))
        var lanes: [Lane] = []
        lanes.reserveCapacity(laneCount)
        let baseLength = fileSize / laneCount
        let remainder = fileSize % laneCount
        for index in 0..<laneCount {
            let start = baseLength * index + (remainder * index) / laneCount
            let end = baseLength * (index + 1) + (remainder * (index + 1)) / laneCount
            guard end > start else { continue }
            lanes.append(Lane(index: index, offset: start, length: end - start))
        }
        self.lanes = lanes
    }

    /// Whether the lanes cover the file exactly once, in order.
    public var coversFileExactly: Bool {
        guard let first = lanes.first, first.offset == 0 else { return false }
        var expected = 0
        for lane in lanes {
            guard lane.offset == expected else { return false }
            expected += lane.length
        }
        return expected == fileSize
    }
}

private actor AFCUploadProgressCounter {
    private let total: Int
    private let handler: (@Sendable (Int) -> Void)?
    private var completed = 0

    init(total: Int, handler: (@Sendable (Int) -> Void)?) {
        self.total = total
        self.handler = handler
    }

    func report(_ count: Int) {
        let increment = max(0, count)
        completed = increment > total - completed ? total : completed + increment
        handler?(completed)
    }
}

/// Writes one package across the plan's lanes, in parallel when the plan says so.
///
/// Every lane speaks its own AFC stream, so a stalled lane cannot hold the others
/// back; the caller only sees the first failure, after all lanes have been closed
/// or cancelled. Nothing is deleted on failure — a half-written package on the
/// device is the caller's to remove, and silently unlinking it could unlink a
/// package another lane is still writing.
public actor ParallelAFCUploader {
    /// The chunk size each lane writes per AFC packet.
    public static let chunkSize = 1 * 1_024 * 1_024

    private let plan: ParallelAFCUploadPlan
    private let remotePath: String
    private var lanes: [AFCUploadLane]

    public init(
        plan: ParallelAFCUploadPlan,
        remotePath: String,
        connections: [any AFCStreamConnection]
    ) throws {
        guard connections.count >= plan.lanes.count else {
            throw AFCError.invalidPlan(
                "The plan needs \(plan.lanes.count) connections; \(connections.count) were given."
            )
        }
        self.plan = plan
        self.remotePath = remotePath
        self.lanes = plan.lanes.enumerated().map { index, lane in
            AFCUploadLane(connection: connections[index], lane: lane, remotePath: remotePath)
        }
    }

    /// Runs the upload and returns the number of bytes the device acknowledged.
    @discardableResult
    public func upload(
        localURL: URL,
        progress: (@Sendable (Int) -> Void)? = nil
    ) async throws -> Int {
        guard plan.coversFileExactly else {
            throw AFCError.invalidPlan("The upload plan does not cover the file exactly once.")
        }
        // The first lane truncates: the others must find the file already sized by
        // it, or they would each truncate the bytes another lane has written.
        try await lanes[0].open(truncating: true)
        for lane in lanes.dropFirst() {
            try await lane.open(truncating: false)
        }
        do {
            let progressCounter = AFCUploadProgressCounter(
                total: plan.fileSize, handler: progress)
            try await withThrowingTaskGroup(of: Int.self) { group in
                for lane in lanes {
                    group.addTask {
                        try await lane.write(from: localURL) { count in
                            await progressCounter.report(count)
                        }
                    }
                }
                var written = 0
                for try await bytes in group { written += bytes }
                guard written == plan.fileSize else {
                    throw AFCError.deviceError(
                        "The device acknowledged \(written) of \(plan.fileSize) bytes.")
                }
            }
        } catch {
            for lane in lanes { await lane.closeQuietly() }
            throw error
        }
        for lane in lanes { try await lane.close() }
        return plan.fileSize
    }
}

/// One AFC stream, positioned at one slice of the file.
actor AFCUploadLane {
    private let connection: any AFCStreamConnection
    private let lane: ParallelAFCUploadPlan.Lane
    private let remotePath: String
    private var packetNumber: UInt64 = 0
    private var fileHandle: UInt64?

    init(
        connection: any AFCStreamConnection,
        lane: ParallelAFCUploadPlan.Lane,
        remotePath: String
    ) {
        self.connection = connection
        self.lane = lane
        self.remotePath = remotePath
    }

    func open(truncating: Bool) async throws {
        var payload = AFCPacketCodec.littleEndian(truncating ? 4 : 2)
        payload.append(AFCPacketCodec.nullTerminatedString(remotePath))
        let response = try await send(.fileOpen, payload: payload)
        guard response.operation == AFCPacketOperation.fileOpenResponse.rawValue,
            let handle = AFCPacketCodec.uint64(in: response.payload)
        else { throw AFCError.malformedPacket }
        fileHandle = handle
    }

    /// Writes this lane's slice and returns its byte count.
    func write(
        from localURL: URL,
        progress: @escaping @Sendable (Int) async -> Void
    ) async throws -> Int {
        guard let fileHandle else {
            throw AFCError.invalidPlan("Lane \(lane.index) was asked to write before it opened.")
        }
        guard let input = try? FileHandle(forReadingFrom: localURL) else {
            throw AFCError.invalidPlan("Could not open the package for lane \(lane.index).")
        }
        defer { try? input.close() }
        try input.seek(toOffset: UInt64(lane.offset))

        var seek = AFCPacketCodec.littleEndian(fileHandle)
        seek.append(AFCPacketCodec.littleEndian(0))
        seek.append(AFCPacketCodec.littleEndian(UInt64(lane.offset)))
        try validate(try await send(.fileSeek, payload: seek), operation: "FileSeek")

        var remaining = lane.length
        var written = 0
        while remaining > 0 {
            guard let chunk = try input.read(upToCount: min(Self.chunkSize, remaining)),
                !chunk.isEmpty
            else { throw AFCError.connectionClosed }
            var payload = AFCPacketCodec.littleEndian(fileHandle)
            payload.append(chunk)
            try validate(try await send(.fileWrite, payload: payload), operation: "FileWrite")
            remaining -= chunk.count
            written += chunk.count
            await progress(chunk.count)
        }
        return written
    }

    func close() async throws {
        guard let fileHandle else { return }
        try validate(
            try await send(.fileClose, payload: AFCPacketCodec.littleEndian(fileHandle)),
            operation: "FileClose"
        )
        self.fileHandle = nil
    }

    /// Closes after a failure without masking the failure with a second one.
    func closeQuietly() async {
        _ = try? await close()
    }

    private static var chunkSize: Int { ParallelAFCUploader.chunkSize }

    private func send(_ operation: AFCPacketOperation, payload: Data) async throws -> AFCPacket {
        let number = packetNumber
        packetNumber &+= 1
        let packet = AFCPacket(packetNumber: number, operation: operation.rawValue, payload: payload)
        try await connection.send(AFCPacketCodec.encode(packet))
        let header = try await connection.receive(count: AFCPacketCodec.headerLength)
        let packetLength = try AFCPacketCodec.packetLength(inHeader: header)
        var response = header
        if packetLength > AFCPacketCodec.headerLength {
            response.append(
                try await connection.receive(count: packetLength - AFCPacketCodec.headerLength))
        }
        let decoded = try AFCPacketCodec.decode(response)
        guard decoded.packetNumber == number else { throw AFCError.malformedPacket }
        return decoded
    }

    private func validate(_ response: AFCPacket, operation: String) throws {
        guard response.operation == AFCPacketOperation.status.rawValue,
            let status = AFCPacketCodec.uint64(in: response.payload)
        else { throw AFCError.malformedPacket }
        guard status == 0 else {
            throw AFCError.deviceError("AFC \(operation) failed with status \(status).")
        }
    }
}
