//
//  AFCParallelUploadTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import XCTest
#if canImport(Network)
    import Network
#endif

@testable import KagiStoreKit

/// The four-lane AFC writer, against a fake device that only understands framing.
final class AFCParallelUploadTests: XCTestCase {
    func testTheHeaderRoundTripsAndRefusesADisagreeingLength() throws {
        let packet = AFCPacket(packetNumber: 7, operation: 0x10, payload: Data([1, 2, 3]))
        let encoded = try AFCPacketCodec.encode(packet)
        XCTAssertEqual(encoded.count, AFCPacketCodec.headerLength + 3)
        XCTAssertTrue(encoded.prefix(8) == AFCPacketCodec.magic)
        XCTAssertEqual(try AFCPacketCodec.packetLength(inHeader: encoded.prefix(40)), encoded.count)
        XCTAssertEqual(try AFCPacketCodec.decode(encoded), packet)

        var wrongLength = encoded
        wrongLength[16] = 0xFF
        XCTAssertThrowsError(try AFCPacketCodec.decode(wrongLength)) { error in
            XCTAssertEqual(error as? AFCError, .malformedPacket)
        }
    }

    func testASmallFileTakesOneLane() throws {
        let plan = try ParallelAFCUploadPlan(fileSize: 1_024, availableConnections: 4)
        XCTAssertEqual(plan.lanes.count, 1)
        XCTAssertFalse(plan.isParallel)
        XCTAssertTrue(plan.coversFileExactly)
    }

    func testALargeFileSplitsIntoFourDisjointRangesThatCoverItExactly() throws {
        let size = 40 * 1_024 * 1_024 + 17
        let plan = try ParallelAFCUploadPlan(fileSize: size, availableConnections: 4)
        XCTAssertEqual(plan.lanes.count, 4)
        XCTAssertTrue(plan.isParallel)
        XCTAssertTrue(plan.coversFileExactly)
        XCTAssertEqual(plan.lanes.map(\.offset), [0, 10 * 1_024 * 1_024 + 4, 20 * 1_024 * 1_024 + 8, 30 * 1_024 * 1_024 + 12])
        XCTAssertEqual(plan.lanes.reduce(0) { $0 + $1.length }, size)
    }

    func testMaximumIntegerFileSizePartitionsWithoutOverflow() throws {
        let plan = try ParallelAFCUploadPlan(
            fileSize: Int.max, availableConnections: 4)
        XCTAssertEqual(plan.lanes.count, 4)
        XCTAssertTrue(plan.coversFileExactly)
        XCTAssertEqual(plan.lanes.first?.offset, 0)
        XCTAssertEqual(plan.lanes.last?.offset, Int.max - plan.lanes.last!.length)
        XCTAssertEqual(plan.lanes.reduce(0) { $0 + $1.length }, Int.max)
    }

    func testFewerConnectionsDegradeInsteadOfFailing() throws {
        let plan = try ParallelAFCUploadPlan(fileSize: 20 * 1_024 * 1_024, availableConnections: 2)
        XCTAssertEqual(plan.lanes.count, 2)
        XCTAssertTrue(plan.coversFileExactly)
    }

    func testAPlanWithoutConnectionsIsRefused() {
        XCTAssertThrowsError(try ParallelAFCUploadPlan(fileSize: 4_096, availableConnections: 0))
        XCTAssertThrowsError(try ParallelAFCUploadPlan(fileSize: 0, availableConnections: 4))
    }

    func testFourLanesWriteEveryByteExactlyOnce() async throws {
        let size = ParallelAFCUploadPlan.parallelThreshold + 4_097
        let bytes = Data((0..<size).map { UInt8(($0 &* 31) & 0xFF) })
        let localURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(UUID().uuidString).ipa")
        try bytes.write(to: localURL)
        defer { try? FileManager.default.removeItem(at: localURL) }

        let device = FakeAFCDevice()
        let connections = (0..<4).map { _ in device.makeConnection() }
        let plan = try ParallelAFCUploadPlan(fileSize: size, availableConnections: 4)
        let uploader = try ParallelAFCUploader(
            plan: plan, remotePath: "/PublicStaging/app.ipa", connections: connections)
        let progress = AFCUploadProgressRecorder()
        let written = try await uploader.upload(localURL: localURL) { bytes in
            progress.record(bytes)
        }

        XCTAssertEqual(written, size)
        let progressValues = progress.values
        XCTAssertFalse(progressValues.isEmpty)
        XCTAssertEqual(progressValues.last, size)
        XCTAssertEqual(progressValues, progressValues.sorted())
        XCTAssertTrue(progressValues.allSatisfy { (0...size).contains($0) })
        let remote = await device.contents
        XCTAssertEqual(remote.count, size)
        XCTAssertEqual(remote, bytes, "the four lanes must reconstruct the package byte for byte")
        let opens = await device.openCount
        XCTAssertEqual(opens, 4)
    }

    func testADeviceRefusalStopsTheUploadAndKeepsTheMessage() async throws {
        let size = ParallelAFCUploadPlan.parallelThreshold + 1
        let localURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(UUID().uuidString).ipa")
        try Data(repeating: 0x41, count: size).write(to: localURL)
        defer { try? FileManager.default.removeItem(at: localURL) }

        let device = FakeAFCDevice(refuseWrites: true)
        let connections = (0..<4).map { _ in device.makeConnection() }
        let plan = try ParallelAFCUploadPlan(fileSize: size, availableConnections: 4)
        let uploader = try ParallelAFCUploader(
            plan: plan, remotePath: "/PublicStaging/app.ipa", connections: connections)

        do {
            _ = try await uploader.upload(localURL: localURL)
            XCTFail("a refused write must fail the upload")
        } catch let error as AFCError {
            guard case .deviceError(let message) = error else {
                return XCTFail("expected a device error, got \(error)")
            }
            XCTAssertTrue(message.contains("FileWrite"))
        }
    }
}

private final class AFCUploadProgressRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [Int] = []
    var values: [Int] { lock.withLock { storage } }
    func record(_ value: Int) { lock.withLock { storage.append(value) } }
}

/// A device that frames AFC packets and keeps a single remote file.
private actor FakeAFCDevice {
    private(set) var contents = Data()
    private(set) var openCount = 0
    private var handles: [UInt64: Int] = [:]
    private var nextHandle: UInt64 = 1
    private let refuseWrites: Bool

    init(refuseWrites: Bool = false) {
        self.refuseWrites = refuseWrites
    }

    func makeConnection() -> FakeAFCConnection { FakeAFCConnection(device: self) }

    func respond(to packet: AFCPacket) -> Data {
        let status = AFCPacketCodec.littleEndian(0)
        switch packet.operation {
        case AFCPacketOperation.fileOpen.rawValue:
            openCount += 1
            let handle = nextHandle
            nextHandle += 1
            handles[handle] = 0
            var payload = AFCPacketCodec.littleEndian(handle)
            payload.append(Data(repeating: 0, count: 24))
            return AFCPacket(
                packetNumber: packet.packetNumber,
                operation: AFCPacketOperation.fileOpenResponse.rawValue,
                payload: payload
            ).encoded()
        case AFCPacketOperation.fileSeek.rawValue:
            if let handle = AFCPacketCodec.uint64(in: packet.payload) {
                // Payload is handle, whence, offset; the offset is what moves.
                let afterWhence = Data(packet.payload.dropFirst(16))
                if let offset = AFCPacketCodec.uint64(in: afterWhence) {
                    handles[handle] = Int(offset)
                }
            }
            return statusPacket(for: packet, payload: status)
        case AFCPacketOperation.fileWrite.rawValue:
            guard !refuseWrites else {
                return statusPacket(for: packet, payload: AFCPacketCodec.littleEndian(0xE0))
            }
            guard let handle = AFCPacketCodec.uint64(in: packet.payload),
                let offset = handles[handle]
            else { return statusPacket(for: packet, payload: AFCPacketCodec.littleEndian(0xE1)) }
            let chunk = Data(packet.payload.dropFirst(8))
            if contents.count < offset + chunk.count {
                contents.append(Data(repeating: 0, count: offset + chunk.count - contents.count))
            }
            contents.replaceSubrange(offset..<(offset + chunk.count), with: chunk)
            handles[handle] = offset + chunk.count
            return statusPacket(for: packet, payload: status)
        case AFCPacketOperation.fileClose.rawValue:
            if let handle = AFCPacketCodec.uint64(in: packet.payload) {
                handles.removeValue(forKey: handle)
            }
            return statusPacket(for: packet, payload: status)
        default:
            return statusPacket(for: packet, payload: AFCPacketCodec.littleEndian(0xEE))
        }
    }

    private func statusPacket(for packet: AFCPacket, payload: Data) -> Data {
        AFCPacket(
            packetNumber: packet.packetNumber,
            operation: AFCPacketOperation.status.rawValue,
            payload: payload
        ).encoded()
    }
}

private extension AFCPacket {
    /// The fake device answers with bytes; the codec's throwing encode is folded
    /// away because a frame it cannot encode is a bug in the test, not the device.
    func encoded() -> Data { (try? AFCPacketCodec.encode(self)) ?? Data() }
}

/// One AFC stream: request out, response in.
private final class FakeAFCConnection: AFCStreamConnection, @unchecked Sendable {
    private let device: FakeAFCDevice
    private let lock = NSLock()
    private var pending = Data()

    init(device: FakeAFCDevice) {
        self.device = device
    }

    func send(_ data: Data) async throws {
        let packet = try AFCPacketCodec.decode(data)
        let response = await device.respond(to: packet)
        lock.lock()
        pending.append(response)
        lock.unlock()
    }

    func receive(count: Int) async throws -> Data {
        lock.lock()
        defer { lock.unlock() }
        guard pending.count >= count else { throw AFCError.connectionClosed }
        let slice = pending.prefix(count)
        pending.removeFirst(count)
        return Data(slice)
    }
}

#if canImport(Network)
    extension AFCParallelUploadTests {
        func testNetworkAFCStreamRefusesZeroPort() {
            XCTAssertThrowsError(
                try NetworkAFCStreamConnection(host: NWEndpoint.Host("127.0.0.1"), port: 0)
            )
        }

        func testNetworkAFCStreamRefusesIOBeforeConnect() async throws {
            let stream = try NetworkAFCStreamConnection(
                host: NWEndpoint.Host("127.0.0.1"), port: 1)
            do {
                try await stream.send(Data([0x01]))
                XCTFail("send before connect must be refused")
            } catch {
                XCTAssertEqual(error as? NetworkAFCStreamConnection.ConnectionError, .notConnected)
            }
            do {
                _ = try await stream.receive(count: 1)
                XCTFail("receive before connect must be refused")
            } catch {
                XCTAssertEqual(error as? NetworkAFCStreamConnection.ConnectionError, .notConnected)
            }
            stream.close()
        }

        func testNetworkAFCStreamRejectsInvalidReadLength() async throws {
            let stream = try NetworkAFCStreamConnection(
                host: NWEndpoint.Host("127.0.0.1"), port: 1)
            do {
                _ = try await stream.receive(count: 0)
                XCTFail("zero-byte reads are invalid")
            } catch {
                XCTAssertEqual(error as? NetworkAFCStreamConnection.ConnectionError, .invalidReadCount)
            }
            stream.close()
        }
    }
#endif

#if canImport(Network)
    extension AFCParallelUploadTests {
        func testCancelledOrUncertainInstallationPreservesRemoteStagingForRecovery() {
            XCTAssertTrue(
                RemoteServiceDiscoveryInstallationProxyClient
                    .shouldPreserveRemoteStagingAfterFailure(
                        CancellationError(), taskIsCancelled: false))
            XCTAssertTrue(
                RemoteServiceDiscoveryInstallationProxyClient
                    .shouldPreserveRemoteStagingAfterFailure(
                        NSError(domain: "transport", code: 1), taskIsCancelled: true))
            XCTAssertFalse(
                RemoteServiceDiscoveryInstallationProxyClient
                    .shouldPreserveRemoteStagingAfterFailure(
                        NSError(domain: "device", code: 2), taskIsCancelled: false))

            XCTAssertTrue(
                RemoteServiceDiscoveryInstallationProxyClient
                    .shouldPreserveRemoteStagingAfterFailure(
                        NSError(domain: "transport", code: 3),
                        taskIsCancelled: false,
                        installCommandWasSent: true))
            XCTAssertTrue(
                RemoteServiceDiscoveryInstallationProxyClient
                    .shouldPreserveRemoteStagingAfterFailure(
                        RemoteServiceDiscoveryInstallationProxyClient.InstallError.completionNotReported,
                        taskIsCancelled: false,
                        installCommandWasSent: true))
            XCTAssertFalse(
                RemoteServiceDiscoveryInstallationProxyClient
                    .shouldPreserveRemoteStagingAfterFailure(
                        RemoteServiceDiscoveryInstallationProxyClient.InstallError.deviceRejected("Rejected"),
                        taskIsCancelled: false,
                        installCommandWasSent: true))
        }

        func testAFCUploadRemotePathMustBeAbsoluteAndCannotTraverse() throws {
            XCTAssertNoThrow(
                try RemoteServiceDiscoveryAFCUploadClient.validateRemotePath(
                    "/PublicStaging/KagiStore.ipa"))
            XCTAssertThrowsError(
                try RemoteServiceDiscoveryAFCUploadClient.validateRemotePath(
                    "PublicStaging/KagiStore.ipa"))
            XCTAssertThrowsError(
                try RemoteServiceDiscoveryAFCUploadClient.validateRemotePath(
                    "/PublicStaging/../Library/KagiStore.ipa"))
            XCTAssertThrowsError(
                try RemoteServiceDiscoveryAFCUploadClient.validateRemotePath(
                    "/PublicStaging/\0KagiStore.ipa"))
        }
    }
#endif
