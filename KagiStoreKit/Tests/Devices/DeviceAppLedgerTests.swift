import XCTest
@testable import KagiStoreKit

final class DeviceAppLedgerTests: XCTestCase {
    private func page(
        device: String,
        date: Date,
        apps: [DeviceAppRecord],
        complete: Bool = true
    ) -> DeviceListingPage {
        DeviceListingPage(
            provenance: DeviceListingProvenance(
                deviceUDID: device,
                retrievedAt: date,
                completeness: complete ? .complete : .incomplete(reason: "page limit")),
            apps: apps)
    }

    func testInstallationsRemainScopedToTheirDevice() throws {
        var ledger = DeviceAppLedger()
        let first = Date(timeIntervalSince1970: 1_000)
        let second = Date(timeIntervalSince1970: 2_000)

        let firstApplied = try ledger.apply(
            page: page(
                device: "device-a", date: first,
                apps: [
                    DeviceAppRecord(
                        bundleIdentifier: "com.example.reader", name: "Reader", versionString: "1.0")
                ]))
        let secondApplied = try ledger.apply(
            page: page(
                device: "device-b", date: second,
                apps: [
                    DeviceAppRecord(
                        bundleIdentifier: "com.example.reader", name: "Reader", versionString: "2.0")
                ]))
        XCTAssertTrue(firstApplied)
        XCTAssertTrue(secondApplied)

        let records = ledger.installations(for: "com.example.reader")
        XCTAssertEqual(records.count, 2)
        XCTAssertEqual(records.first?.deviceUDID, "DEVICE-B")
        XCTAssertEqual(records.first?.versionString, "2.0")
        XCTAssertEqual(records.last?.deviceUDID, "DEVICE-A")
        XCTAssertEqual(records.last?.versionString, "1.0")
        XCTAssertTrue(records.allSatisfy(\.isPresent))
    }

    func testLedgerRetainsBuildVersionSeparately() throws {
        var ledger = DeviceAppLedger()
        _ = try ledger.apply(
            page: page(
                device: "device-a", date: Date(timeIntervalSince1970: 1_000),
                apps: [
                    DeviceAppRecord(
                        bundleIdentifier: "com.example.reader",
                        name: "Reader",
                        versionString: "2.4",
                        buildVersion: "204")
                ]))
        let observed = ledger.installations(for: "com.example.reader").first
        XCTAssertEqual(observed?.versionString, "2.4")
        XCTAssertEqual(observed?.buildVersion, "204")
        XCTAssertTrue(ledger.isStructurallyValid)
    }

    func testVerifiedInstallAddsOnlyPositiveDeviceObservation() throws {
        var ledger = DeviceAppLedger()
        let changed = try ledger.recordVerifiedInstallation(
            DeviceAppRecord(
                bundleIdentifier: "com.example.reader",
                name: "Reader",
                versionString: "2.4",
                buildVersion: "204"),
            deviceUDID: "device-a",
            at: Date(timeIntervalSince1970: 2_000))
        XCTAssertTrue(changed)
        let installation = ledger.installations(for: "com.example.reader").first
        XCTAssertEqual(installation?.deviceUDID, "DEVICE-A")
        XCTAssertEqual(installation?.versionString, "2.4")
        XCTAssertEqual(installation?.buildVersion, "204")
        XCTAssertTrue(installation?.isPresent == true)
        XCTAssertFalse(installation?.lastListingWasComplete ?? true)
        XCTAssertTrue(ledger.isStructurallyValid)
    }

    func testCompleteListingMarksMissingAppsAbsentOnlyOnThatDevice() throws {
        var ledger = DeviceAppLedger()
        let date = Date(timeIntervalSince1970: 1_000)
        _ = try ledger.apply(
            page: page(
                device: "device-a", date: date,
                apps: [
                    DeviceAppRecord(bundleIdentifier: "com.example.one", name: "One", versionString: "1"),
                    DeviceAppRecord(bundleIdentifier: "com.example.two", name: "Two", versionString: "1"),
                ]))
        _ = try ledger.apply(
            page: page(
                device: "device-b", date: date,
                apps: [
                    DeviceAppRecord(
                        bundleIdentifier: "com.example.two", name: "Two", versionString: "1")
                ]))

        _ = try ledger.apply(
            page: page(
                device: "device-a",
                date: Date(timeIntervalSince1970: 2_000),
                apps: [
                    DeviceAppRecord(
                        bundleIdentifier: "com.example.one", name: "One", versionString: "2")
                ]))

        let one = ledger.installations(for: "com.example.one")
        let two = ledger.installations(for: "com.example.two")
        XCTAssertEqual(one.first(where: { $0.deviceUDID == "DEVICE-A" })?.isPresent, true)
        XCTAssertEqual(two.first(where: { $0.deviceUDID == "DEVICE-A" })?.isPresent, false)
        XCTAssertEqual(two.first(where: { $0.deviceUDID == "DEVICE-B" })?.isPresent, true)
    }

    func testIncompleteListingNeverMarksAnUnlistedAppAbsent() throws {
        var ledger = DeviceAppLedger()
        _ = try ledger.apply(
            page: page(
                device: "device-a", date: Date(timeIntervalSince1970: 1_000),
                apps: [
                    DeviceAppRecord(
                        bundleIdentifier: "com.example.reader", name: "Reader", versionString: "1")
                ]))
        _ = try ledger.apply(
            page: page(
                device: "device-a", date: Date(timeIntervalSince1970: 2_000),
                apps: [], complete: false))

        XCTAssertEqual(
            ledger.installations(for: "com.example.reader").first?.isPresent, true)
    }

    func testOutOfOrderListingCannotOverwriteNewerDeviceState() throws {
        var ledger = DeviceAppLedger()
        _ = try ledger.apply(
            page: page(
                device: "device-a", date: Date(timeIntervalSince1970: 2_000),
                apps: [
                    DeviceAppRecord(
                        bundleIdentifier: "com.example.reader", name: "Reader", versionString: "2")
                ]))
        let changed = try ledger.apply(
            page: page(
                device: "device-a", date: Date(timeIntervalSince1970: 1_000),
                apps: [
                    DeviceAppRecord(
                        bundleIdentifier: "com.example.reader", name: "Reader", versionString: "1")
                ]))

        XCTAssertFalse(changed)
        XCTAssertEqual(
            ledger.installations(for: "com.example.reader").first?.versionString, "2")
    }

    func testSameTimestampListingCannotReplaceAnAcceptedPage() throws {
        var ledger = DeviceAppLedger()
        let timestamp = Date(timeIntervalSince1970: 1_000)
        _ = try ledger.apply(
            page: page(
                device: "device-a", date: timestamp,
                apps: [
                    DeviceAppRecord(
                        bundleIdentifier: "com.example.reader", name: "Reader", versionString: "1")
                ]))
        let changed = try ledger.apply(
            page: page(
                device: "device-a", date: timestamp,
                apps: [
                    DeviceAppRecord(
                        bundleIdentifier: "com.example.reader", name: "Reader", versionString: "2")
                ]))

        XCTAssertFalse(changed)
        XCTAssertEqual(
            ledger.installations(for: "com.example.reader").first?.versionString, "1")
    }

    func testNonSideloadedAndMalformedRecordsAreNotTracked() throws {
        var ledger = DeviceAppLedger()
        _ = try ledger.apply(
            page: page(
                device: "device-a", date: Date(timeIntervalSince1970: 1_000),
                apps: [
                    DeviceAppRecord(
                        bundleIdentifier: "com.example.reader", name: "Reader", versionString: "1"),
                    DeviceAppRecord(
                        bundleIdentifier: "com.apple.mobilemail", name: "Mail",
                        versionString: "1", isSideloaded: false),
                    DeviceAppRecord(
                        bundleIdentifier: "invalid", name: "Invalid", versionString: "1"),
                    DeviceAppRecord(
                        bundleIdentifier: "com.example.reader", name: "Duplicate", versionString: "9"),
                ]))

        let records = ledger.installations(for: "com.example.reader")
        XCTAssertEqual(records.count, 1)
        XCTAssertEqual(records.first?.name, "Reader")
        XCTAssertNil(ledger.installations(for: "com.apple.mobilemail").first)
        XCTAssertNil(ledger.installations(for: "invalid").first)
    }

    func testLedgerRoundTripsAndValidatesItsPersistedShape() throws {
        var ledger = DeviceAppLedger()
        _ = try ledger.apply(
            page: page(
                device: "device-a", date: Date(timeIntervalSince1970: 1_000),
                apps: [
                    DeviceAppRecord(
                        bundleIdentifier: "com.example.reader", name: "Reader", versionString: "1")
                ]))
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let restored = try decoder.decode(DeviceAppLedger.self, from: encoder.encode(ledger))

        XCTAssertTrue(restored.isStructurallyValid)
        XCTAssertEqual(restored, ledger)
    }

    func testDeviceAndAppBoundsAreEnforced() throws {
        var ledger = DeviceAppLedger()
        let oversized = (0...DeviceAppLedger.maximumAppsPerDevice).map { index in
            DeviceAppRecord(
                bundleIdentifier: "com.example.app\(index)",
                name: "App \(index)", versionString: "1")
        }
        XCTAssertThrowsError(
            try ledger.apply(
                page: page(
                    device: "device-a", date: Date(timeIntervalSince1970: 1_000),
                    apps: oversized)))
        XCTAssertTrue(ledger.devices.isEmpty)

        for index in 0..<(DeviceAppLedger.maximumDevices + 1) {
            _ = try ledger.apply(
                page: page(
                    device: "device-\(index)",
                    date: Date(timeIntervalSince1970: Double(index + 1)),
                    apps: []))
        }
        XCTAssertEqual(ledger.devices.count, DeviceAppLedger.maximumDevices)
        XCTAssertFalse(ledger.devices.contains { $0.deviceUDID == "DEVICE-0" })
    }
}
