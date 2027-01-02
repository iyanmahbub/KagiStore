//
//  RemoteServiceDiscoveryInstallationServiceTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//

import Foundation
import XCTest
@testable import KagiStoreKit

final class RemoteServiceDiscoveryInstallationServiceTests: XCTestCase {
    func testPlistServiceWritesFourByteBigEndianXMLPlistFrame() async throws {
        let stream = FakePlistServiceStream()
        let service = RemoteServiceDiscoveryPlistService(stream: stream)
        try await service.send(["Command": "Install", "PackagePath": "/PublicStaging/app.ipa"])

        let sent = stream.sent
        XCTAssertEqual(sent.count, 1)
        XCTAssertGreaterThan(sent[0].count, 4)
        let bytes = sent[0]
        let length =
            (UInt32(bytes[0]) << 24)
            | (UInt32(bytes[1]) << 16)
            | (UInt32(bytes[2]) << 8)
            | UInt32(bytes[3])
        XCTAssertEqual(Int(length), bytes.count - 4)
        let decoded = try PropertyListSerialization.propertyList(
            from: Data(bytes.dropFirst(4)), options: [], format: nil
        )
        let request = try XCTUnwrap(decoded as? [String: Any])
        XCTAssertEqual(request["Command"] as? String, "Install")
        XCTAssertEqual(request["PackagePath"] as? String, "/PublicStaging/app.ipa")
    }

    func testPlistServiceReadsLengthPrefixedPlistResponse() async throws {
        let response: [String: Any] = ["Status": "Complete", "PercentComplete": 100]
        let stream = FakePlistServiceStream(response: response)
        let service = RemoteServiceDiscoveryPlistService(stream: stream)
        let decoded = try await service.receive()
        XCTAssertEqual(decoded["Status"] as? String, "Complete")
        XCTAssertEqual((decoded["PercentComplete"] as? NSNumber)?.intValue, 100)
    }

    func testPlistServiceRejectsZeroLengthAndMalformedPropertyList() async throws {
        let zeroLength = RemoteServiceDiscoveryPlistService(
            stream: FakePlistServiceStream(incoming: Data([0, 0, 0, 0]))
        )
        do {
            _ = try await zeroLength.receive()
            XCTFail("zero-length plist frame must fail")
        } catch {
            XCTAssertEqual(
                error as? RemoteServiceDiscoveryPlistService.ServiceError,
                .invalidFrameLength
            )
        }

        let malformed = RemoteServiceDiscoveryPlistService(
            stream: FakePlistServiceStream(incoming: Data([0, 0, 0, 1, 0xff]))
        )
        do {
            _ = try await malformed.receive()
            XCTFail("invalid plist bytes must fail")
        } catch {
            XCTAssertEqual(
                error as? RemoteServiceDiscoveryPlistService.ServiceError,
                .malformedPropertyList
            )
        }
    }
}

#if canImport(Network)
    extension RemoteServiceDiscoveryInstallationServiceTests {
        func testAFCStagingRemovalIsIdempotentForMissingFiles() {
            XCTAssertTrue(
                RemoteServiceDiscoveryAFCFileOperations.removalStatusIsComplete(0))
            XCTAssertTrue(
                RemoteServiceDiscoveryAFCFileOperations.removalStatusIsComplete(8))
            XCTAssertFalse(
                RemoteServiceDiscoveryAFCFileOperations.removalStatusIsComplete(10))
        }

        func testInstallationProxyRequestShapes() throws {
            let install = RemoteServiceDiscoveryInstallationProxyClient.makeInstallRequest(
                packagePath: "/PublicStaging/KagiStore.ipa",
                clientOptions: ["PackageType": "Developer"]
            )
            XCTAssertEqual(install["Command"] as? String, "Install")
            XCTAssertEqual(install["PackagePath"] as? String, "/PublicStaging/KagiStore.ipa")
            XCTAssertEqual(
                (install["ClientOptions"] as? [String: String])?["PackageType"],
                "Developer"
            )

            let browse = RemoteServiceDiscoveryInstallationProxyClient.makeBrowseRequest()
            XCTAssertEqual(browse["Command"] as? String, "Browse")
            XCTAssertNotNil((browse["ClientOptions"] as? [String: [String]])?["ReturnAttributes"])

            let uninstall = RemoteServiceDiscoveryInstallationProxyClient.makeUninstallRequest(
                bundleIdentifier: "com.example.app", clientOptions: [:]
            )
            XCTAssertEqual(uninstall["Command"] as? String, "Uninstall")
            XCTAssertEqual(uninstall["ApplicationIdentifier"] as? String, "com.example.app")
        }

        func testPostInstallTransportFailureRemainsAnUnknownDeviceOutcome() {
            let uncertain = RemoteServiceDiscoveryInstallationProxyClient.InstallError
                .outcomeUnknown("connection closed before Complete")
            let rejected = RemoteServiceDiscoveryInstallationProxyClient.InstallError
                .deviceRejected("installation rejected")

            XCTAssertTrue(
                RemoteServiceDiscoveryInstallationProxyClient.outcomeIsUnknown(uncertain))
            XCTAssertFalse(
                RemoteServiceDiscoveryInstallationProxyClient.outcomeIsUnknown(rejected))
            XCTAssertTrue(
                RemoteServiceDiscoveryInstallationProxyClient.shouldPreserveRemoteStagingAfterFailure(
                    uncertain, taskIsCancelled: false, installCommandWasSent: true))
            XCTAssertFalse(
                RemoteServiceDiscoveryInstallationProxyClient.shouldPreserveRemoteStagingAfterFailure(
                    rejected, taskIsCancelled: false, installCommandWasSent: true))
        }

        func testMisagentRequestShapesAndStatusValidation() throws {
            let profile = Data([0x01, 0x02, 0x03])
            XCTAssertEqual(RemoteServiceDiscoveryMisagentClient.maximumReturnedProfiles, 128)
            XCTAssertEqual(
                RemoteServiceDiscoveryMisagentClient.maximumTotalReturnedProfileByteCount,
                32 * 1_024 * 1_024)
            let install = RemoteServiceDiscoveryMisagentClient.makeInstallRequest(profileData: profile)
            XCTAssertEqual(install["MessageType"] as? String, "Install")
            XCTAssertEqual(install["Profile"] as? Data, profile)
            XCTAssertEqual(install["ProfileType"] as? String, "Provisioning")

            let remove = RemoteServiceDiscoveryMisagentClient.makeRemoveRequest(
                profileIdentifier: "profile.example"
            )
            XCTAssertEqual(remove["MessageType"] as? String, "Remove")
            XCTAssertEqual(remove["ProfileID"] as? String, "profile.example")

            let copyAll = RemoteServiceDiscoveryMisagentClient.makeCopyAllRequest()
            XCTAssertEqual(copyAll["MessageType"] as? String, "CopyAll")
            XCTAssertNoThrow(
                try RemoteServiceDiscoveryMisagentClient.validateSuccess(
                    ["Status": NSNumber(value: 0)]
                ))
            XCTAssertThrowsError(
                try RemoteServiceDiscoveryMisagentClient.validateSuccess(
                    ["Status": NSNumber(value: 7)]
                )
            ) {
                XCTAssertEqual(
                    $0 as? RemoteServiceDiscoveryMisagentClient.MisagentError,
                    .deviceRejected(7)
                )
            }
            XCTAssertThrowsError(try RemoteServiceDiscoveryMisagentClient.validateSuccess([:])) {
                XCTAssertEqual(
                    $0 as? RemoteServiceDiscoveryMisagentClient.MisagentError,
                    .malformedResponse
                )
            }
        }
    }
#endif

private final class FakePlistServiceStream: AFCStreamConnection, @unchecked Sendable {
    private let lock = NSLock()
    private var incoming: Data
    private var sentFrames: [Data] = []

    init(response: [String: Any]) {
        let payload =
            (try? PropertyListSerialization.data(
                fromPropertyList: response, format: .xml, options: 0
            )) ?? Data()
        let length = UInt32(payload.count)
        var framed = Data([
            UInt8((length >> 24) & 0xff),
            UInt8((length >> 16) & 0xff),
            UInt8((length >> 8) & 0xff),
            UInt8(length & 0xff),
        ])
        framed.append(payload)
        incoming = framed
    }

    init(incoming: Data) {
        self.incoming = incoming
    }

    var sent: [Data] {
        return lock.withLock { sentFrames }
    }

    func send(_ data: Data) async throws {
        lock.withLock { sentFrames.append(data) }
    }

    func receive(count: Int) async throws -> Data {
        try lock.withLock {
            guard count > 0, incoming.count >= count else {
                throw AFCError.connectionClosed
            }
            let result = Data(incoming.prefix(count))
            incoming.removeFirst(count)
            return result
        }
    }
}
