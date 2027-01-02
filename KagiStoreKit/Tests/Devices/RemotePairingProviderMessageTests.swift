//
//  RemotePairingProviderMessageTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

final class RemotePairingProviderMessageTests: XCTestCase {
    func testInstallTerminalStateAllowsSafeTransferCleanup() {
        for state in ["installed", "failed", "cancelled", "abandoned"] {
            let response = RemotePairingProviderResponse(
                requestID: UUID(), succeeded: true, state: state)
            XCTAssertTrue(response.installHasReachedTerminalState, state)
        }
        for state in ["idle", "installing", "cancelling", "interrupted", "unknown"] {
            let response = RemotePairingProviderResponse(
                requestID: UUID(), succeeded: false, state: state)
            XCTAssertFalse(response.installHasReachedTerminalState, state)
        }
    }

    func testInterruptedResolutionRequestCarriesOperationIdentifier() throws {
        let operationID = UUID()
        let request = RemotePairingProviderRequest(
            operation: .resolveInterruptedInstall,
            operationID: operationID)
        let decoded = try JSONDecoder().decode(
            RemotePairingProviderRequest.self,
            from: JSONEncoder().encode(request))
        XCTAssertEqual(decoded.operation, .resolveInterruptedInstall)
        XCTAssertEqual(decoded.operationID, operationID)
    }

    func testInstallStatusAcknowledgesKnownTerminalOutcomes() {
        // IPC success means the operation ID was resolved. It is independent
        // of whether InstallationProxy installed, failed, or was cancelled.
        for state in ["installed", "failed", "cancelled", "interrupted"] {
            let response = RemotePairingProviderResponse(
                requestID: UUID(), succeeded: true, state: state)
            XCTAssertTrue(response.succeeded, state)
            XCTAssertEqual(response.state, state)
        }

        let unknown = RemotePairingProviderResponse(
            requestID: UUID(), succeeded: false, state: "unknown")
        XCTAssertFalse(unknown.succeeded)
    }

    func testRequestRoundTripsWithoutSecretFields() throws {
        let request = RemotePairingProviderRequest(
            operation: .installPackage,
            fileName: "123E4567-E89B-12D3-A456-426614174000.ipa",
            sha256: String(repeating: "a", count: 64),
            bundleIdentifier: "com.example.install",
            pageOffset: 50,
            pageLimit: 50,
            operationID: UUID()
        )
        let decoded = try JSONDecoder().decode(
            RemotePairingProviderRequest.self,
            from: JSONEncoder().encode(request)
        )

        XCTAssertEqual(decoded.version, 1)
        XCTAssertEqual(decoded.requestID, request.requestID)
        XCTAssertEqual(decoded.operation, .installPackage)
        XCTAssertEqual(decoded.fileName, request.fileName)
        XCTAssertEqual(decoded.sha256, request.sha256)
        XCTAssertEqual(decoded.pageOffset, 50)
        XCTAssertEqual(decoded.pageLimit, 50)
        XCTAssertEqual(decoded.operationID, request.operationID)
        XCTAssertEqual(decoded.bundleIdentifier, "com.example.install")
    }

    func testListingResponseRoundTripsAppRecords() throws {
        let response = RemotePairingProviderResponse(
            requestID: UUID(),
            succeeded: true,
            state: "listed",
            apps: [
                DeviceAppRecord(
                    bundleIdentifier: "com.example.app",
                    name: "Example",
                    versionString: "1.2"
                )
            ],
            totalCount: 101,
            nextOffset: 50,
            isComplete: false,
            progressFraction: 0.42,
            progressStage: "Uploading package",
            capabilitiesRawValue: DeviceLinkCapabilities.installPackage.rawValue
        )
        let decoded = try JSONDecoder().decode(
            RemotePairingProviderResponse.self,
            from: JSONEncoder().encode(response)
        )

        XCTAssertEqual(decoded.requestID, response.requestID)
        XCTAssertEqual(decoded.apps?.count, 1)
        XCTAssertEqual(decoded.apps?.first?.bundleIdentifier, "com.example.app")
        XCTAssertEqual(decoded.totalCount, 101)
        XCTAssertEqual(decoded.nextOffset, 50)
        XCTAssertEqual(decoded.isComplete, false)
        XCTAssertEqual(decoded.progressFraction, 0.42)
        XCTAssertEqual(decoded.progressStage, "Uploading package")
        XCTAssertEqual(
            decoded.capabilitiesRawValue,
            DeviceLinkCapabilities.installPackage.rawValue)
    }

    func testInstallStatusAndCancellationCarryTheSameOperationIdentifier() throws {
        let operationID = UUID()
        for operation in [
            RemotePairingProviderRequest.Operation.installStatus,
            .cancelInstall,
        ] {
            let request = RemotePairingProviderRequest(
                operation: operation,
                operationID: operationID
            )
            let decoded = try JSONDecoder().decode(
                RemotePairingProviderRequest.self,
                from: JSONEncoder().encode(request)
            )
            XCTAssertEqual(decoded.operation, operation)
            XCTAssertEqual(decoded.operationID, operationID)
        }
    }

    func testProvisioningProfileOperationsAndSummaryRoundTrip() throws {
        let profileID = UUID().uuidString
        for operation in [
            RemotePairingProviderRequest.Operation.listProvisioningProfiles,
            .installProvisioningProfile,
            .removeProvisioningProfile,
        ] {
            let request = RemotePairingProviderRequest(
                operation: operation,
                fileName: operation == .installProvisioningProfile
                    ? UUID().uuidString + ".mobileprovision" : nil,
                sha256: operation == .installProvisioningProfile
                    ? String(repeating: "a", count: 64) : nil,
                profileIdentifier: operation == .removeProvisioningProfile
                    ? profileID : nil)
            let decoded = try JSONDecoder().decode(
                RemotePairingProviderRequest.self,
                from: JSONEncoder().encode(request))
            XCTAssertEqual(decoded.operation, operation)
            XCTAssertEqual(decoded.profileIdentifier, request.profileIdentifier)
        }

        let summary = RemotePairingProvisioningProfileSummary(
            uuid: profileID,
            name: "Development Profile",
            teamName: "KagiStore Team",
            expirationDate: Date(timeIntervalSince1970: 1_900_000_000),
            signatureVerified: true)
        let response = RemotePairingProviderResponse(
            requestID: UUID(),
            succeeded: true,
            state: "profiles-listed",
            provisioningProfiles: [summary])
        let decoded = try JSONDecoder().decode(
            RemotePairingProviderResponse.self,
            from: JSONEncoder().encode(response))
        XCTAssertEqual(decoded.provisioningProfiles?.count, 1)
        XCTAssertEqual(decoded.provisioningProfiles?.first?.uuid, profileID)
        XCTAssertEqual(decoded.provisioningProfiles?.first?.signatureVerified, true)
    }

    func testResponseBoundsFailureMessage() {
        let response = RemotePairingProviderResponse(
            requestID: UUID(),
            succeeded: false,
            state: "failed",
            message: String(repeating: "x", count: 1_000),
            progressStage: String(repeating: "s", count: 200)
        )
        XCTAssertEqual(response.message?.count, 512)
        XCTAssertEqual(response.progressStage?.count, 80)
    }
}
