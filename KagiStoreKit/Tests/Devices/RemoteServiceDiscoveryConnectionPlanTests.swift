//
//  RemoteServiceDiscoveryConnectionPlanTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import XCTest
@testable import KagiStoreKit

final class RemoteServiceDiscoveryConnectionPlanTests: XCTestCase {
    private func catalogue() throws -> RemoteServiceDiscoveryCatalogue {
        let payload = Data(
            #"""
            {
              "MessageType": "Handshake",
              "MessagingProtocolVersion": 3,
              "Properties": { "ProductType": "iPhone15,3" },
              "Services": {
                "com.apple.remote": {
                  "Port": 52286,
                  "Entitlement": "com.apple.remote",
                  "Properties": { "UsesRemoteXPC": true, "ServiceVersion": 2 }
                },
                "com.apple.lockdown": {
                  "Port": "52287",
                  "Properties": { "UsesRemoteXPC": false }
                },
                "com.apple.afc.shim.remote": {
                  "Port": 52288,
                  "Properties": { "UsesRemoteXPC": false }
                },
                "com.apple.mobile.installation_proxy.shim.remote": {
                  "Port": 52289,
                  "Properties": { "UsesRemoteXPC": false }
                },
                "com.apple.misagent.shim.remote": {
                  "Port": 52290,
                  "Properties": { "UsesRemoteXPC": false }
                }
              }
            }
            """#.utf8)
        return try RemoteServiceDiscoveryCatalogue.decodeHandshakePayload(payload)
    }

    func testResolvesRemoteXPCServiceToAdvertisedPort() throws {
        let endpoint = try RemoteServiceDiscoveryEndpoint(host: "fd00::1", port: 58783)
        let plan = try RemoteServiceDiscoveryConnectionPlan.resolve(
            endpoint: endpoint,
            catalogue: catalogue(),
            serviceName: "com.apple.remote"
        )
        XCTAssertEqual(plan.endpoint.host, "fd00::1")
        XCTAssertEqual(plan.endpoint.port, 58783)
        XCTAssertEqual(plan.servicePort, 52286)
        XCTAssertEqual(plan.kind, .remoteXPC)
        XCTAssertEqual(plan.entitlement, "com.apple.remote")
        XCTAssertEqual(plan.serviceVersion, 2)
    }

    func testResolvesLockdownServiceAsCheckinRequired() throws {
        let endpoint = try RemoteServiceDiscoveryEndpoint(host: "fd00::1", port: 58783)
        let plan = try RemoteServiceDiscoveryConnectionPlan.resolve(
            endpoint: endpoint,
            catalogue: catalogue(),
            serviceName: "com.apple.lockdown"
        )
        XCTAssertEqual(plan.servicePort, 52287)
        XCTAssertEqual(plan.kind, .lockdownCheckin)
    }

    func testDoesNotGuessUnadvertisedServiceOrPort() throws {
        let endpoint = try RemoteServiceDiscoveryEndpoint(host: "fd00::1", port: 58783)
        XCTAssertThrowsError(
            try RemoteServiceDiscoveryConnectionPlan.resolve(
                endpoint: endpoint,
                catalogue: catalogue(),
                serviceName: "com.apple.not-advertised"
            )
        ) {
            XCTAssertEqual(
                $0 as? RemoteServiceDiscoveryConnectionPlan.PlanError,
                .serviceNotAdvertised("com.apple.not-advertised")
            )
        }
    }

    func testRejectsInvalidEndpoint() {
        XCTAssertThrowsError(try RemoteServiceDiscoveryEndpoint(host: " ", port: 58783)) {
            XCTAssertEqual(
                $0 as? RemoteServiceDiscoveryConnectionPlan.PlanError,
                .invalidEndpoint
            )
        }
        XCTAssertThrowsError(try RemoteServiceDiscoveryEndpoint(host: "fd00::1", port: 0)) {
            XCTAssertEqual(
                $0 as? RemoteServiceDiscoveryConnectionPlan.PlanError,
                .invalidEndpoint
            )
        }
    }

    func testRSDInstallationServiceNamesResolveAsLockdownCheckinServices() throws {
        let endpoint = try RemoteServiceDiscoveryEndpoint(host: "fd00::1", port: 58_783)
        let catalogue = try catalogue()
        let expected: [(String, UInt16)] = [
            ("com.apple.afc.shim.remote", 52_288),
            ("com.apple.mobile.installation_proxy.shim.remote", 52_289),
            ("com.apple.misagent.shim.remote", 52_290),
        ]
        for (name, port) in expected {
            let plan = try RemoteServiceDiscoveryConnectionPlan.resolve(
                endpoint: endpoint, catalogue: catalogue, serviceName: name)
            XCTAssertEqual(plan.servicePort, port)
            XCTAssertEqual(plan.kind, .lockdownCheckin)
        }
    }

    func testBuildsRSDEndpointFromAuthenticatedCDTunnelNegotiation() throws {
        let info = RemotePairingCDTunnelInfo(
            clientAddress: "fd00::2",
            clientNetmask: "ffff:ffff:ffff:ffff::",
            clientMTU: 1_500,
            serverAddress: "fd00::1",
            serverRSDPort: 58_783
        )
        let endpoint = try RemoteServiceDiscoveryEndpoint(cdtunnelInfo: info)
        XCTAssertEqual(endpoint.host, "fd00::1")
        XCTAssertEqual(endpoint.port, 58_783)
    }

    func testServicePlanWithoutRouteAuthorizationCannotBeUsed() async throws {
        let endpoint = try RemoteServiceDiscoveryEndpoint(host: "fd00::1", port: 58_783)
        let plan = try RemoteServiceDiscoveryConnectionPlan.resolve(
            endpoint: endpoint,
            catalogue: catalogue(),
            serviceName: "com.apple.afc.shim.remote"
        )
        do {
            try await plan.validateRoute()
            XCTFail("A raw service plan must not bypass authenticated route authorization")
        } catch {
            XCTAssertEqual(
                error as? RemotePairingAuthenticatedCDTunnelLifecycle.LifecycleError,
                .packetRouteNotActive
            )
        }
    }

    func testRejectsInvalidServiceName() throws {
        let endpoint = try RemoteServiceDiscoveryEndpoint(host: "fd00::1", port: 58783)
        XCTAssertThrowsError(
            try RemoteServiceDiscoveryConnectionPlan.resolve(
                endpoint: endpoint,
                catalogue: catalogue(),
                serviceName: "bad\0name"
            )
        ) {
            XCTAssertEqual(
                $0 as? RemoteServiceDiscoveryConnectionPlan.PlanError,
                .invalidServiceName
            )
        }
    }
}
