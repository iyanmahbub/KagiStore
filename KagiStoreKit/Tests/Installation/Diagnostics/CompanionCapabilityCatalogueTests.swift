import XCTest
@testable import KagiStoreKit

final class CompanionCapabilityCatalogueTests: XCTestCase {
    func testRemotePairingWorkflowsReflectImplementedNativePathAndExternalGate() {
        let workflows = Dictionary(
            uniqueKeysWithValues: CompanionCapabilityCatalogue.workflows.map { ($0.id, $0) })

        XCTAssertEqual(workflows["device-pair"]?.availability, .native)
        XCTAssertEqual(workflows["device-install-direct"]?.availability, .native)
        XCTAssertEqual(workflows["device-loopback"]?.availability, .native)

        XCTAssertTrue(workflows["device-pair"]?.detail.contains("iOS 27") == true)
        XCTAssertTrue(workflows["device-install-direct"]?.detail.contains("Network Extension entitlement") == true)
        XCTAssertTrue(workflows["device-loopback"]?.detail.contains("Packet Tunnel provider") == true)
    }

    func testBackupCatalogueDoesNotClaimPersistentTweakPayloadPortability() {
        let workflows = Dictionary(
            uniqueKeysWithValues: CompanionCapabilityCatalogue.workflows.map { ($0.id, $0) })

        XCTAssertTrue(workflows["data-backup"]?.detail.contains("persistent per-app tweak payload bytes") == true)
        XCTAssertTrue(workflows["data-restore"]?.detail.contains("content-addressed tweak payloads") == true)
    }
}
