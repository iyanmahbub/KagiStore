// Copyright (c) KagiStore. All rights reserved.

import Foundation
import XCTest
@testable import KagiStoreMachO

@MainActor
final class VirtualContainerProfileTests: XCTestCase {
    func testProfilesKeepLegacyDefaultDataAndIsolateAdditionalWorkspaces() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("KagiProfileTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let legacyRoot = root.appendingPathComponent("VirtualSandbox", isDirectory: true)
        let indexURL = root.appendingPathComponent("Support/container-profiles.json")
        let store = VirtualContainerProfileStore(metadataURL: indexURL, legacyRootDirectory: legacyRoot)

        let initial = try store.load()
        let defaultProfile = try XCTUnwrap(initial.first)
        let workProfile = try store.createProfile(name: "Work")

        XCTAssertTrue(defaultProfile.isDefault)
        XCTAssertEqual(store.containerDirectory(for: defaultProfile), legacyRoot)
        XCTAssertNotEqual(store.containerDirectory(for: workProfile), legacyRoot)
        XCTAssertNotEqual(
            defaultProfile.keychainServiceName(applicationService: "com.example.app"),
            workProfile.keychainServiceName(applicationService: "com.example.app")
        )
        XCTAssertThrowsError(try store.createProfile(name: "work"))

        let updated = try store.setLaunchMode(.jitless, for: workProfile.id)
        XCTAssertEqual(updated.first(where: { $0.id == workProfile.id })?.launchMode, .jitless)
        XCTAssertThrowsError(try store.removeProfile(id: defaultProfile.id))
        XCTAssertEqual(try store.removeProfile(id: workProfile.id).count, 1)
    }
}
