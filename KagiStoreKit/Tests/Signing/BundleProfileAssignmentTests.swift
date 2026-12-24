//
//  BundleProfileAssignmentTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import XCTest
@testable import KagiStoreKit

final class BundleProfileAssignmentTests: XCTestCase {
    private let mainIdentifier = "com.example.app"
    private let extensionIdentifier = "com.example.app.widget"

    func testMainExecutableAuthorizationStaysBoundToSelectedMainProfile() throws {
        let main = makeProfile(
            prefix: "MAIN123456", bundleIdentifier: mainIdentifier, uuid: "main-profile")
        let nested = makeProfile(
            prefix: "NEST123456", bundleIdentifier: mainIdentifier, uuid: "nested-profile")

        let authorization = try BundleSigningSupport.appExecutableAuthorization(
            for: mainIdentifier,
            isMainBundle: true,
            mainProfile: main,
            extensionProfiles: [nested],
            profileAssignments: [mainIdentifier: nested.uuid],
            requestedEntitlements: [:],
            increaseMemoryLimit: false,
            appGroups: nil)

        XCTAssertEqual(authorization.profile.uuid, main.uuid)
        XCTAssertEqual(
            authorization.entitlements["application-identifier"] as? String,
            "MAIN123456.\(mainIdentifier)")
    }

    func testNestedExecutableUsesAssignedProfileAndItsOwnEntitlementGrant() throws {
        let main = makeProfile(
            prefix: "MAIN123456", bundleIdentifier: mainIdentifier, uuid: "main-profile",
            extraEntitlements: ["get-task-allow": true])
        let alternateNested = makeProfile(
            prefix: "NEST123456", bundleIdentifier: extensionIdentifier,
            uuid: "alternate-nested-profile")
        let nested = makeProfile(
            prefix: "NEST123456", bundleIdentifier: extensionIdentifier, uuid: "nested-profile",
            extraEntitlements: [
                "get-task-allow": false,
                "com.apple.security.application-groups": ["group.example.widget"],
            ])

        let mainAuthorization = try BundleSigningSupport.appExecutableAuthorization(
            for: mainIdentifier,
            isMainBundle: true,
            mainProfile: main,
            extensionProfiles: [nested],
            profileAssignments: [extensionIdentifier: nested.uuid],
            requestedEntitlements: [:],
            increaseMemoryLimit: false,
            appGroups: nil)
        let nestedAuthorization = try BundleSigningSupport.appExecutableAuthorization(
            for: extensionIdentifier,
            isMainBundle: false,
            mainProfile: main,
            extensionProfiles: [alternateNested, nested],
            profileAssignments: [extensionIdentifier: nested.uuid],
            requestedEntitlements: [:],
            increaseMemoryLimit: false,
            appGroups: nil)

        XCTAssertEqual(mainAuthorization.profile.uuid, main.uuid)
        XCTAssertEqual(nestedAuthorization.profile.uuid, nested.uuid)
        XCTAssertEqual(
            nestedAuthorization.entitlements["application-identifier"] as? String,
            "NEST123456.\(extensionIdentifier)")
        XCTAssertEqual(nestedAuthorization.entitlements["get-task-allow"] as? Bool, false)
        XCTAssertEqual(mainAuthorization.entitlements["get-task-allow"] as? Bool, true)
        XCTAssertEqual(
            nestedAuthorization.entitlements["com.apple.security.application-groups"] as? [String],
            ["group.example.widget"])
    }

    func testMissingNestedAssignmentFailsEvenWithOneCandidate() {
        let main = makeProfile(
            prefix: "MAIN123456", bundleIdentifier: mainIdentifier, uuid: "main-profile")
        let nested = makeProfile(
            prefix: "NEST123456", bundleIdentifier: extensionIdentifier, uuid: "nested-profile")

        XCTAssertThrowsError(try authorizeNested(main: main, profiles: [nested], assignments: [:]))
    }

    func testMismatchedNestedAssignmentFailsInsteadOfFallingBack() {
        let main = makeProfile(
            prefix: "MAIN123456", bundleIdentifier: mainIdentifier, uuid: "main-profile")
        let valid = makeProfile(
            prefix: "NEST123456", bundleIdentifier: extensionIdentifier, uuid: "valid-profile")
        let other = makeProfile(
            prefix: "OTHER12345", bundleIdentifier: "com.example.other", uuid: "other-profile")

        XCTAssertThrowsError(
            try authorizeNested(
                main: main, profiles: [valid, other],
                assignments: [extensionIdentifier: other.uuid]))
    }

    func testDuplicateAssignedUUIDIsRejectedAsAmbiguous() {
        let main = makeProfile(
            prefix: "MAIN123456", bundleIdentifier: mainIdentifier, uuid: "main-profile")
        let first = makeProfile(
            prefix: "NEST123456", bundleIdentifier: extensionIdentifier, uuid: "duplicate")
        let second = makeProfile(
            prefix: "NEST123456", bundleIdentifier: extensionIdentifier, uuid: "duplicate")

        XCTAssertThrowsError(
            try authorizeNested(
                main: main, profiles: [first, second],
                assignments: [extensionIdentifier: "duplicate"]))
    }

    func testUnverifiedNestedProfileCannotAuthorizeExecutableEntitlements() {
        let main = makeProfile(
            prefix: "MAIN123456", bundleIdentifier: mainIdentifier, uuid: "main-profile")
        let unverified = makeProfile(
            prefix: "NEST123456", bundleIdentifier: extensionIdentifier,
            uuid: "unverified-profile", signatureVerified: false)

        XCTAssertThrowsError(
            try authorizeNested(
                main: main, profiles: [unverified],
                assignments: [extensionIdentifier: unverified.uuid]))
    }

    func testNestedEntitlementOutsideAssignedProfileGrantFails() {
        let main = makeProfile(
            prefix: "MAIN123456", bundleIdentifier: mainIdentifier, uuid: "main-profile")
        let nested = makeProfile(
            prefix: "NEST123456", bundleIdentifier: extensionIdentifier, uuid: "nested-profile",
            extraEntitlements: [
                "com.apple.security.application-groups": ["group.example.allowed"]
            ])

        XCTAssertThrowsError(
            try BundleSigningSupport.appExecutableAuthorization(
                for: extensionIdentifier,
                isMainBundle: false,
                mainProfile: main,
                extensionProfiles: [nested],
                profileAssignments: [extensionIdentifier: nested.uuid],
                requestedEntitlements: [
                    "com.apple.security.application-groups": ["group.example.denied"]
                ],
                increaseMemoryLimit: false,
                appGroups: nil)) { error in
            XCTAssertEqual(
                error as? EntitlementsPolicy.PolicyError,
                .entitlementNotGranted(key: "com.apple.security.application-groups"))
        }
    }

    private func authorizeNested(
        main: ProvisioningProfile,
        profiles: [ProvisioningProfile],
        assignments: [String: String]
    ) throws -> BundleSigningSupport.AppExecutableAuthorization {
        try BundleSigningSupport.appExecutableAuthorization(
            for: extensionIdentifier,
            isMainBundle: false,
            mainProfile: main,
            extensionProfiles: profiles,
            profileAssignments: assignments,
            requestedEntitlements: [:],
            increaseMemoryLimit: false,
            appGroups: nil)
    }

    private func makeProfile(
        prefix: String,
        bundleIdentifier: String,
        uuid: String,
        extraEntitlements: [String: Any] = [:],
        signatureVerified: Bool = true
    ) -> ProvisioningProfile {
        var entitlements: [String: Any] = [
            "application-identifier": "\(prefix).\(bundleIdentifier)",
            "team-identifier": "TEAM123456",
            "com.apple.developer.team-identifier": "TEAM123456",
            "get-task-allow": true,
        ]
        entitlements.merge(extraEntitlements, uniquingKeysWith: { _, new in new })
        let entitlementsData = try! PropertyListSerialization.data(
            fromPropertyList: entitlements, format: .binary, options: 0)
        return ProvisioningProfile(
            name: "Deterministic profile fixture",
            uuid: uuid,
            teamName: "Fixture Team",
            teamIdentifiers: ["TEAM123456"],
            applicationIdentifierPrefixes: [prefix],
            appName: "Fixture",
            creationDate: nil,
            expirationDate: Date(timeIntervalSince1970: 4_102_444_800),
            entitlementsData: entitlementsData,
            developerCertificates: [],
            provisionedDevices: ["FIXTURE-DEVICE"],
            provisionsAllDevices: false,
            rawData: Data("fixture profile \(uuid)".utf8),
            signatureVerified: signatureVerified)
    }
}
