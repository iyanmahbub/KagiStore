//
//  DeviceServiceRequestValidationTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

private actor DeviceRequestRecordingChannel: DeviceServiceChannel {
    private(set) var requests: [DeviceServiceRequest] = []
    private let response: DeviceServiceResponse

    init(response: DeviceServiceResponse) { self.response = response }

    func send(_ request: DeviceServiceRequest) async throws -> DeviceServiceResponse {
        requests.append(request)
        return response
    }

    func requestCount() -> Int { requests.count }
}

final class DeviceServiceRequestValidationTests: XCTestCase {
    private func authorization(
        capabilities: DeviceLinkCapabilities = .allKnown
    ) throws -> DeviceSessionAuthorization {
        let device = DeviceRegistry.Device(
            identifier: "DEVICE-1", name: "Test iPhone", transport: .lockdown,
            pairingRecordIDs: ["record-1"])
        let audit = PairingKeySetAudit.Report(
            format: .lockdown, presentKeys: ["HostID"], absentOptionalKeys: [], issues: [])
        return try DeviceSessionAuthorization.grant(
            device: device, linkState: .ready(udid: device.identifier),
            capabilities: capabilities, keySetAudit: audit)
    }

    func testAFCRejectsInstallOperationBeforeChannelAccess() async throws {
        let channel = DeviceRequestRecordingChannel(
            response: DeviceServiceResponse(payload: .installed(bundleIdentifier: "app.example.demo")))
        let coordinator = DeviceServiceCoordinator(
            channel: channel, authorization: try authorization())
        let request = DeviceServiceRequest(
            service: .afc,
            operation: .installPackage(bundleIdentifier: "app.example.demo", path: "/stage/app.ipa"))

        do {
            _ = try await coordinator.perform(request)
            XCTFail("AFC copy capability must not be accepted as an install service")
        } catch let error as DeviceServiceError {
            guard case .invalidRequest = error else {
                return XCTFail("unexpected error: \\(error)")
            }
        }
        let sentCount = await channel.requestCount()\n        XCTAssertEqual(sentCount, 0)
    }

    func testInstallationProxyRejectsFileCopyOperation() throws {
        let request = DeviceServiceRequest(
            service: .installationProxy,
            operation: .copyFile(devicePath: "/PublicStaging/app.ipa", bytes: Data([1])))
        XCTAssertThrowsError(try request.validate()) { error in
            guard let typed = error as? DeviceServiceError, case .invalidRequest = typed else {
                return XCTFail("unexpected error: \\(error)")
            }
        }
    }

    func testDevicePathsRejectTraversalAndRepeatedSeparators() {
        for path in ["/private/../Library/app.ipa", "/private//app.ipa", "/private/./app.ipa", "relative/app.ipa"] {
            let request = DeviceServiceRequest(
                service: .installationProxy,
                operation: .installPackage(bundleIdentifier: nil, path: path))
            XCTAssertThrowsError(try request.validate(), "accepted unsafe path: \\(path)")
        }
    }

    func testTimeoutMustBeFiniteAndBounded() {
        for timeout in [Double.nan, Double.infinity, -1, 0, 120.1] {
            let request = DeviceServiceRequest(
                service: .installationProxy,
                operation: .listApplications,
                timeout: timeout)
            XCTAssertThrowsError(try request.validate(), "accepted timeout: \\(timeout)")
        }
    }

    func testListingRequiresListingCapabilityNotInstallCapability() throws {
        let session = try authorization(capabilities: .installPackage)
        let request = DeviceServiceRequest(
            service: .installationProxy, operation: .listApplications)
        XCTAssertThrowsError(try session.checkAuthorization(for: request)) { error in
            XCTAssertEqual(
                error as? DeviceServiceError,
                .capabilityNotNegotiated(.listInstalledApps))
        }
    }

    func testAFCRequiresItsOwnFileTransferCapability() throws {
        let session = try authorization(capabilities: .installPackage)
        let request = DeviceServiceRequest(
            service: .afc,
            operation: .copyFile(devicePath: "/PublicStaging/file.bin", bytes: Data([1])))
        XCTAssertThrowsError(try session.checkAuthorization(for: request)) { error in
            XCTAssertEqual(
                error as? DeviceServiceError,
                .capabilityNotNegotiated(.fileTransfer))
        }
    }

    func testAFCSuccessRecordsFileTransferNotInstallation() async throws {
        let channel = DeviceRequestRecordingChannel(
            response: DeviceServiceResponse(payload: .fileCopied(devicePath: "/PublicStaging/file.bin")))
        let coordinator = DeviceServiceCoordinator(
            channel: channel, authorization: try authorization())
        let request = DeviceServiceRequest(
            service: .afc,
            operation: .copyFile(devicePath: "/PublicStaging/file.bin", bytes: Data([1, 2, 3])))
        let result = try await coordinator.perform(request)
        XCTAssertTrue(result.observedCapabilities.fileTransfer)
        XCTAssertFalse(result.observedCapabilities.installs)
    }

    func testMalformedInstalledBundleIdentifierIsRejected() {
        let request = DeviceServiceRequest(
            service: .installationProxy,
            operation: .installPackage(bundleIdentifier: nil, path: "/stage/app.ipa"))
        let response = DeviceServiceResponse(payload: .installed(bundleIdentifier: "not a bundle id"))
        XCTAssertThrowsError(try DeviceServiceCoordinator.validated(response, for: request)) { error in
            guard let typed = error as? DeviceServiceError, case .malformedResponse = typed else {
                return XCTFail("unexpected error: \\(error)")
            }
        }
    }

    func testDuplicateApplicationIdentifiersAreRejected() {
        let request = DeviceServiceRequest(
            service: .installationProxy, operation: .listApplications)
        let duplicate = DeviceApplication(bundleIdentifier: "app.example.demo")
        let response = DeviceServiceResponse(payload: .applications([duplicate, duplicate]))
        XCTAssertThrowsError(try DeviceServiceCoordinator.validated(response, for: request)) { error in
            guard case .malformedResponse = error as? DeviceServiceError else {
                return XCTFail("unexpected error: \\(error)")
            }
        }
    }
}
