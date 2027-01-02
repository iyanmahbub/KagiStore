import XCTest
@testable import KagiStoreKit

final class ProfileOnlyRefreshCompatibilityTests: XCTestCase {
    private let appID = "ABCDE12345.com.example.reader"
    private let deviceID = "00008030-001C195E0E91802E"
    private let certificate = Data([0x01, 0x02, 0x03])

    private func profile(
        appID: String? = nil,
        expires: Date,
        certificates: [Data]? = nil,
        devices: [String]? = nil,
        allDevices: Bool = false,
        additionalEntitlements: [String: Any] = [:]
    ) throws -> ProvisioningProfile {
        var entitlements: [String: Any] = [
            "application-identifier": appID ?? self.appID,
            "com.apple.developer.team-identifier": "ABCDE12345",
            "com.apple.security.application-groups": ["group.com.example.reader"],
        ]
        for (key, value) in additionalEntitlements { entitlements[key] = value }
        let root: [String: Any] = [
            "UUID": UUID().uuidString,
            "ExpirationDate": expires,
            "Entitlements": entitlements,
            "ApplicationIdentifierPrefix": ["ABCDE12345"],
            "TeamIdentifier": ["ABCDE12345"],
            "DeveloperCertificates": certificates ?? [certificate],
            "ProvisionedDevices": devices ?? [deviceID],
            "ProvisionsAllDevices": allDevices,
        ]
        let data = try PropertyListSerialization.data(
            fromPropertyList: root, format: .xml, options: 0)
        return try ProvisioningProfile.parse(data)
    }

    func testCompatibleRenewalPreservesAppGrantCertificateAndDevice() throws {
        let now = Date(timeIntervalSince1970: 1_000)
        let current = try profile(expires: now.addingTimeInterval(86_400))
        let renewed = try profile(expires: now.addingTimeInterval(7 * 86_400))

        XCTAssertNil(
            ProfileOnlyRefreshCompatibility.incompatibility(
                current: current, renewed: renewed, deviceUDID: deviceID, now: now))
    }

    func testAdditionalEntitlementRequiresFullResign() throws {
        let now = Date(timeIntervalSince1970: 1_000)
        let current = try profile(expires: now.addingTimeInterval(86_400))
        let renewed = try profile(
            expires: now.addingTimeInterval(7 * 86_400),
            additionalEntitlements: ["com.apple.developer.networking.networkextension": true])

        XCTAssertNotNil(
            ProfileOnlyRefreshCompatibility.incompatibility(
                current: current, renewed: renewed, deviceUDID: deviceID, now: now))
    }

    func testChangedCertificateRequiresFullResign() throws {
        let now = Date(timeIntervalSince1970: 1_000)
        let current = try profile(expires: now.addingTimeInterval(86_400))
        let renewed = try profile(
            expires: now.addingTimeInterval(7 * 86_400),
            certificates: [Data([0x09, 0x08, 0x07])])

        XCTAssertNotNil(
            ProfileOnlyRefreshCompatibility.incompatibility(
                current: current, renewed: renewed, deviceUDID: deviceID, now: now))
    }

    func testDeviceBoundRenewalRequiresExactTargetDevice() throws {
        let now = Date(timeIntervalSince1970: 1_000)
        let current = try profile(expires: now.addingTimeInterval(86_400))
        let renewed = try profile(expires: now.addingTimeInterval(7 * 86_400))

        XCTAssertNotNil(
            ProfileOnlyRefreshCompatibility.incompatibility(
                current: current, renewed: renewed, deviceUDID: nil, now: now))
        XCTAssertNotNil(
            ProfileOnlyRefreshCompatibility.incompatibility(
                current: current, renewed: renewed,
                deviceUDID: "00008030-OTHERDEVICE", now: now))
    }

    func testRenewalMustExtendAnUnexpiredCurrentProfile() throws {
        let now = Date(timeIntervalSince1970: 1_000)
        let current = try profile(expires: now.addingTimeInterval(86_400))
        let sameExpiry = try profile(expires: current.expirationDate)
        let expired = try profile(expires: now.addingTimeInterval(-60))

        XCTAssertNotNil(
            ProfileOnlyRefreshCompatibility.incompatibility(
                current: current, renewed: sameExpiry, deviceUDID: deviceID, now: now))
        XCTAssertNotNil(
            ProfileOnlyRefreshCompatibility.incompatibility(
                current: current, renewed: expired, deviceUDID: deviceID, now: now))
    }

    func testDifferentAppIDCannotUseProfileOnlyRenewal() throws {
        let now = Date(timeIntervalSince1970: 1_000)
        let current = try profile(expires: now.addingTimeInterval(86_400))
        let renewed = try profile(
            appID: "ABCDE12345.com.example.other",
            expires: now.addingTimeInterval(7 * 86_400))

        XCTAssertNotNil(
            ProfileOnlyRefreshCompatibility.incompatibility(
                current: current, renewed: renewed, deviceUDID: deviceID, now: now))
    }
}
