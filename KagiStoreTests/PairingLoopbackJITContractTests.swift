// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreNetwork
import Storage
import XCTest

final class PairingLoopbackJITContractTests: XCTestCase {
    func testPairingVersionModesAndValidatedActivityCode() throws {
        XCTAssertEqual(PairingWorkflowSelector.select(forOSVersion: "26.3"), .pairingFileImport)
        XCTAssertEqual(PairingWorkflowSelector.select(forOSVersion: "26.4"), .remotePairingRequired)
        XCTAssertEqual(PairingWorkflowSelector.select(forOSVersion: "27.0"), .onDevicePairing)
        var state = try PairingActivityState(verificationCode: "004219")
        try state.transition(to: .verifying)
        try state.transition(to: .verified)
        XCTAssertEqual(state.verificationCode, "004219")
        XCTAssertThrowsError(try PairingActivityState(verificationCode: "12A456"))
    }

    func testLoopbackYAMLRoutesOnlyPrivateTunnelPrefix() {
        let yaml = LoopbackYAMLProfile.yaml(brandName: "Test")
        XCTAssertTrue(yaml.contains("loopback-address:\n    - 10.7.1.1"))
        XCTAssertTrue(yaml.contains("route-address:\n    - 10.7.0.0/16"))
        XCTAssertTrue(yaml.contains("inet4-route-address:\n    - 10.7.0.0/16"))
        XCTAssertFalse(yaml.contains("0.0.0.0/0"))
        XCTAssertFalse(yaml.contains("::/0"))
    }

    func testJITScriptValidationAndAppBinding() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = try JITScriptStore(directory: folder)
        for unsafeName in ["../escape.js", "folder\\escape.js"] {
            do {
                _ = try await store.importScript(data: Data("let x = 1".utf8), fileName: unsafeName)
                XCTFail("Unsafe JIT script path was accepted")
            } catch let error as JITScriptStore.ScriptError {
                XCTAssertEqual(error, .invalidFileName)
            }
        }
        for invalidData in [Data(), Data([0xFF])] {
            do {
                _ = try await store.importScript(data: invalidData, fileName: "helper.js")
                XCTFail("Invalid JIT script data was accepted")
            } catch let error as JITScriptStore.ScriptError {
                XCTAssertEqual(error, .emptyOrInvalidUTF8)
            }
        }
        let record = try await store.importScript(data: Data("console.log('ok')".utf8), fileName: "helper.js")
        try await store.assign(scriptID: record.id, to: "com.example.app")
        let assigned = try await store.assignedScript(for: "COM.EXAMPLE.APP")
        XCTAssertEqual(assigned?.record, record)
        XCTAssertEqual(assigned?.source, "console.log('ok')")
    }
}
