import XCTest
@testable import KagiStoreKit

/// Independent per-bundle profile matching: the main app and every
/// extension authorize on their own.
final class ProfileMatcherTests: XCTestCase {
    func testExactProfileBeatsWildcardForTheSameBundle() throws {
        let exact = makeProfile(appID: "TEAM123.com.example.app")
        let wildcard = makeProfile(appID: "TEAM123.*")
        let matcher = ProfileMatcher(profiles: [wildcard, exact])

        XCTAssertEqual(matcher.covering("com.example.app")?.applicationIdentifier,
                       "TEAM123.com.example.app")
        // The wildcard still covers everything else.
        XCTAssertEqual(matcher.covering("com.example.widget")?.applicationIdentifier,
                       "TEAM123.*")
    }

    func testMainProfileAloneDoesNotAuthorizeAnExtension() {
        // Only the main app's explicit profile exists; the extension
        // needs its own.
        let main = makeProfile(appID: "TEAM123.com.example.app")
        let matcher = ProfileMatcher(profiles: [main])

        XCTAssertNotNil(matcher.covering("com.example.app"))
        XCTAssertNil(matcher.covering("com.example.app.widget"))

        XCTAssertThrowsError(
            try matcher.validate(mainIdentifier: "com.example.app",
                                 extensionIdentifiers: ["com.example.app.widget"])) { error in
            guard case ProfileMatcher.MatchError.uncovered(let identifier) = error else {
                return XCTFail("expected uncovered, got \(error)")
            }
            XCTAssertEqual(identifier, "com.example.app.widget")
        }
    }

    func testExtensionProfileAuthorizesItsOwnExtension() throws {
        let main = makeProfile(appID: "TEAM123.com.example.app")
        let widget = makeProfile(appID: "TEAM123.com.example.app.widget")
        let matcher = ProfileMatcher(profiles: [main, widget])

        let resolved = try matcher.validate(
            mainIdentifier: "com.example.app",
            extensionIdentifiers: ["com.example.app.widget"])

        XCTAssertEqual(resolved["com.example.app"]?.applicationIdentifier,
                       "TEAM123.com.example.app")
        XCTAssertEqual(resolved["com.example.app.widget"]?.applicationIdentifier,
                       "TEAM123.com.example.app.widget")
    }

    func testWildcardProfileCoversMainAndExtension() throws {
        let wildcard = makeProfile(appID: "TEAM123.*")
        let matcher = ProfileMatcher(profiles: [wildcard])

        let resolved = try matcher.validate(
            mainIdentifier: "com.example.app",
            extensionIdentifiers: ["com.example.app.widget", "com.example.app.watch"])

        XCTAssertEqual(resolved.count, 3)
        for profile in resolved.values {
            XCTAssertEqual(profile.applicationIdentifier, "TEAM123.*")
        }
    }

    func testDeviceEligibilityRequiresListedUDID() {
        let development = makeProfile(appID: "TEAM123.com.example.app",
                                      devices: ["0000-AAAA"])
        XCTAssertTrue(development.isEligible(forDeviceUDID: "0000-aaaa"))
        XCTAssertFalse(development.isEligible(forDeviceUDID: "0000-BBBB"))
        XCTAssertFalse(development.isEligible(forDeviceUDID: nil))

        let enterprise = makeProfile(appID: "TEAM123.com.example.app",
                                     allDevices: true)
        XCTAssertTrue(enterprise.isEligible(forDeviceUDID: nil))

        let distributionWithoutDeviceList = makeProfile(
            appID: "TEAM123.com.example.app")
        XCTAssertFalse(distributionWithoutDeviceList.isEligible(forDeviceUDID: nil))
        XCTAssertFalse(distributionWithoutDeviceList.isEligible(forDeviceUDID: "0000-AAAA"))
    }

    func testExpiredProfilesAreNeverChosen() {
        let expired = makeProfile(appID: "TEAM123.*",
                                  expires: Date().addingTimeInterval(-3600))
        let matcher = ProfileMatcher(profiles: [expired])
        XCTAssertNil(matcher.covering("com.example.app"))
    }

    // MARK: - Fixtures

    private func makeProfile(appID: String,
                             expires: Date = Date().addingTimeInterval(30 * 86_400),
                             devices: [String]? = nil,
                             allDevices: Bool = false) -> ProvisioningProfile {
        let entitlements: [String: Any] = [
            "application-identifier": appID,
            "team-identifier": "TEAM123",
        ]
        let data = try! PropertyListSerialization.data(fromPropertyList: entitlements,
                                                       format: .binary, options: 0)
        return ProvisioningProfile(
            name: "Test Profile",
            uuid: "00000000-0000-0000-0000-000000000001",
            teamName: "Example Team",
            teamIdentifiers: ["TEAM123"],
            appName: nil,
            creationDate: nil,
            expirationDate: expires,
            entitlementsData: data,
            developerCertificates: [],
            provisionedDevices: devices,
            provisionsAllDevices: allDevices,
            rawData: Data(),
            signatureVerified: true)
    }
}
