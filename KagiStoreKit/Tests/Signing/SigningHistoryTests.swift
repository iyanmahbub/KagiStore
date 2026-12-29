//
//  SigningHistoryTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import XCTest
@testable import KagiStoreKit

final class SigningHistoryTests: XCTestCase {
    func testHistoryPersistsSecretFreeSigningMetadataAndDeletesSafely() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("kagi-sign-history-\(UUID().uuidString)", isDirectory: true)
        let file = directory.appendingPathComponent("history.json")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SigningHistoryStore(fileURL: file)
        let record = SigningHistoryRecord(
            packageName: "/private/input/App.ipa",
            displayName: "Example App",
            outcome: .succeeded,
            backendID: "core",
            backendName: "Core",
            executedBackendID: "native",
            executedBackendName: "Native",
            certificateFingerprint: String(repeating: "a", count: 64),
            certificateName: "Developer Certificate",
            profileUUID: "PROFILE-UUID",
            bundleIdentifier: "com.example.app",
            version: "2.4",
            deliveryChannel: "export",
            deliveryStatus: .exported,
            deliveryArtifactSHA256: String(repeating: "b", count: 64),
            presetID: UUID(),
            presetName: "Native strict")

        try await store.append(record)
        let restored = try await SigningHistoryStore(fileURL: file).load()
        XCTAssertEqual(restored.count, 1)
        XCTAssertEqual(restored[0].id, record.id)
        XCTAssertEqual(restored[0].packageName, "App.ipa")
        XCTAssertEqual(restored[0].certificateFingerprint, record.certificateFingerprint)
        XCTAssertEqual(restored[0].backendName, "Core")
        XCTAssertEqual(restored[0].executedBackendName, "Native")
        XCTAssertEqual(restored[0].profileUUID, "PROFILE-UUID")
        XCTAssertEqual(restored[0].deliveryChannel, "export")
        XCTAssertEqual(restored[0].deliveryStatus, .exported)
        XCTAssertEqual(restored[0].deliveryArtifactSHA256, String(repeating: "b", count: 64))
        XCTAssertFalse(String(data: try Data(contentsOf: file), encoding: .utf8)!.contains("password"))

        try await store.remove(ids: [record.id])
        let afterDelete = try await store.snapshot()
        XCTAssertTrue(afterDelete.isEmpty)
    }

    func testHistoryPersistsSigningReportWithoutEntitlementValuesOrSecrets() async throws {
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("kagi-sign-report-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let store = SigningHistoryStore(fileURL: file)
        let record = SigningHistoryRecord(
            packageName: "Demo.ipa",
            outcome: .succeeded,
            backendName: "Core",
            executedBackendName: "Native",
            certificateFingerprint: String(repeating: "a", count: 64),
            profileUUID: "MAIN-PROFILE",
            profileAssignments: [
                .init(bundleIdentifier: "com.example.demo", profileUUID: "MAIN-PROFILE"),
                .init(bundleIdentifier: "com.example.demo.widget", profileUUID: "WIDGET-PROFILE"),
            ],
            appBundleInventory: ["com.example.demo", "com.example.demo.widget"],
            signedImageCount: 7,
            inputPackageSHA256: String(repeating: "b", count: 64),
            requestedEntitlementKeys: ["com.apple.security.application-groups", "vendor.api-token"],
            codeDirectoryVerification: .verified,
            cmsVerification: .verified,
            resourceSealVerification: .verified,
            entitlementAuthorizationVerification: .verified)

        try await store.append(record)
        let restored = try await SigningHistoryStore(fileURL: file).load()
        let report = try XCTUnwrap(restored.first)
        XCTAssertEqual(report.profileAssignments?.count, 2)
        XCTAssertEqual(report.appBundleInventory?.count, 2)
        XCTAssertEqual(report.signedImageCount, 7)
        XCTAssertEqual(report.inputPackageSHA256, String(repeating: "b", count: 64))
        XCTAssertEqual(report.codeDirectoryVerification, .verified)
        XCTAssertEqual(report.cmsVerification, .verified)
        XCTAssertEqual(report.resourceSealVerification, .verified)
        XCTAssertEqual(report.entitlementAuthorizationVerification, .verified)
        let persisted = try String(contentsOf: file, encoding: .utf8)
        XCTAssertFalse(persisted.contains("vendor.api-token"))
        XCTAssertFalse(persisted.contains("private-key"))
    }

    func testHistorySeparatesVerificationFailureFromCancellation() async throws {
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("kagi-terminal-sign-history-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let store = SigningHistoryStore(fileURL: file)
        let failed = SigningHistoryRecord(
            packageName: "Failed.ipa",
            outcome: .failed,
            codeDirectoryVerification: .failed,
            cmsVerification: .failed,
            resourceSealVerification: .failed,
            entitlementAuthorizationVerification: .notCompleted,
            failureStage: "Signing",
            failureReason: "Deep signature verification failed.",
            recoverySuggestion: "Correct the package or signing inputs, then retry.")
        let cancelled = SigningHistoryRecord(
            packageName: "Cancelled.ipa",
            outcome: .cancelled,
            codeDirectoryVerification: .notCompleted,
            cmsVerification: .notCompleted,
            resourceSealVerification: .notCompleted,
            entitlementAuthorizationVerification: .notCompleted)
        try await store.append(failed)
        try await store.append(cancelled)

        let restored = try await SigningHistoryStore(fileURL: file).load()
        let failedReport = try XCTUnwrap(restored.first { $0.id == failed.id })
        let cancelledReport = try XCTUnwrap(restored.first { $0.id == cancelled.id })
        XCTAssertEqual(failedReport.codeDirectoryVerification, .failed)
        XCTAssertEqual(failedReport.failureStage, "Signing")
        XCTAssertEqual(cancelledReport.outcome, .cancelled)
        XCTAssertEqual(cancelledReport.cmsVerification, .notCompleted)
    }

    func testSigningHistoryRetainsSafeSourceProvenanceAcrossReload() async throws {
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("kagi-source-sign-history-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let provenance = LibraryEntry.SourceProvenance(
            feedID: URL(string: "https://feed.example/apps.json?token=private#fragment")!,
            appRecordID: "com.example.reader",
            version: "4.2",
            linkID: "sha256:public-digest")
        XCTAssertEqual(provenance.feedID.absoluteString, "https://feed.example/apps.json")

        let store = SigningHistoryStore(fileURL: file)
        let record = SigningHistoryRecord(
            packageName: "Reader.ipa",
            outcome: .succeeded,
            bundleIdentifier: "com.example.reader",
            version: "4.2",
            sourceProvenance: provenance)
        try await store.append(record)
        let restored = try await SigningHistoryStore(fileURL: file).load()
        XCTAssertEqual(restored.first?.sourceProvenance, provenance)
        let bytes = try String(contentsOf: file, encoding: .utf8)
        XCTAssertFalse(bytes.contains("private"))
    }

    func testSignedArtifactCanHaveSeparateFailedDeliveryStatus() async throws {
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("kagi-delivery-history-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let store = SigningHistoryStore(fileURL: file)
        let record = SigningHistoryRecord(
            packageName: "Example.ipa",
            displayName: "Example",
            outcome: .succeeded,
            bundleIdentifier: "com.example.app",
            version: "3.0",
            failureReason: "OTA handoff was declined",
            recoverySuggestion: "Verify device state before retrying.",
            deliveryChannel: "ota",
            deliveryStatus: .failed)

        try await store.append(record)
        let restored = try await SigningHistoryStore(fileURL: file).load()
        XCTAssertEqual(restored.first?.outcome, .succeeded)
        XCTAssertEqual(restored.first?.deliveryStatus, .failed)
        XCTAssertEqual(restored.first?.deliveryChannel, "ota")
        XCTAssertEqual(restored.first?.recoverySuggestion, "Verify device state before retrying.")
    }

    func testDeviceInstallHistoryRequiresTunnelAndArtifactIdentity() {
        let requestWithoutDigest = SigningHistoryRecord(
            packageName: "Example.ipa",
            outcome: .succeeded,
            deliveryChannel: "tunnel",
            deliveryStatus: .deviceInstallRequested)
        XCTAssertFalse(requestWithoutDigest.isValid)

        let requestWithDigest = SigningHistoryRecord(
            packageName: "Example.ipa",
            outcome: .succeeded,
            deliveryChannel: "tunnel",
            deliveryStatus: .deviceInstallRequested,
            deliveryArtifactSHA256: String(repeating: "d", count: 64))
        XCTAssertTrue(requestWithDigest.isValid)
    }

    func testHistoryRejectsDeliveryReceiptChannelMismatch() {
        let mismatch = SigningHistoryRecord(
            packageName: "Example.ipa",
            outcome: .succeeded,
            deliveryChannel: "ota",
            deliveryStatus: .exported,
            deliveryArtifactSHA256: String(repeating: "c", count: 64))
        XCTAssertFalse(mismatch.isValid)
    }

    func testLegacyArrayMigratesAndMalformedRowsAreSkipped() async throws {
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("kagi-legacy-sign-history-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let row = SigningHistoryRecord(
            packageName: "old.ipa", outcome: .failed,
            failureReason: "Profile mismatch")
        let valid = try JSONEncoder().encode(row)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: valid) as? [String: Any])
        object["unexpectedLegacyField"] = "ignored"
        let bytes = try JSONSerialization.data(withJSONObject: [object, ["bad": true]])
        try bytes.write(to: file)

        let store = SigningHistoryStore(fileURL: file)
        let loaded = try await store.load()
        XCTAssertEqual(loaded.map(\.id), [row.id])
        let migrationNotice = await store.statusMessage()
        XCTAssertNotNil(migrationNotice)
        let persisted = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        XCTAssertEqual(persisted["schemaVersion"] as? Int, 1)
        XCTAssertEqual((persisted["records"] as? [Any])?.count, 1)
    }

    func testCorruptDocumentIsPreservedUntilExplicitClear() async throws {
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("kagi-corrupt-sign-history-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let corrupt = Data("not-json".utf8)
        try corrupt.write(to: file)
        let store = SigningHistoryStore(fileURL: file)

        do {
            _ = try await store.load()
            XCTFail("Expected corrupt history to fail closed")
        } catch SigningHistoryStore.HistoryError.corruptDocument {}
        do {
            try await store.append(SigningHistoryRecord(packageName: "new.ipa", outcome: .failed))
            XCTFail("Corrupt history must not be overwritten implicitly")
        } catch SigningHistoryStore.HistoryError.corruptDocument {}
        XCTAssertEqual(try Data(contentsOf: file), corrupt)

        try await store.clear()
        let afterClear = try await store.snapshot()
        XCTAssertTrue(afterClear.isEmpty)
    }

    func testExplicitClearRecoversOversizedRegularHistoryFile() async throws {
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("kagi-oversized-sign-history-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data(repeating: 0x20, count: 4 * 1_048_576 + 1).write(to: file)
        let store = SigningHistoryStore(fileURL: file)

        do {
            _ = try await store.load()
            XCTFail("Expected oversized history to fail closed")
        } catch SigningHistoryStore.HistoryError.oversizedFile {}

        try await store.clear()
        let cleared = try await store.snapshot()
        XCTAssertTrue(cleared.isEmpty)
        XCTAssertLessThan(try Data(contentsOf: file).count, 4 * 1_048_576)
    }

    func testHistoryRedactsURLsAndSecretLikeFailureDetails() {
        let record = SigningHistoryRecord(
            packageName: "App.ipa", outcome: .failed,
            failureReason: "Could not fetch https://user:pass@example.test/app?token=abc token=xyz from /Users/person/Packages/App.ipa")
        XCTAssertFalse(record.failureReason?.contains("user:pass") == true)
        XCTAssertFalse(record.failureReason?.contains("abc") == true)
        XCTAssertFalse(record.failureReason?.contains("xyz") == true)
        XCTAssertFalse(record.failureReason?.contains("/Users/person") == true)
        XCTAssertTrue(record.isValid)
    }

    func testSharedPolicyStoreSnapshotsPresetAndForcesVerification() {
        let policyStore = SigningPolicyStore(
            SigningPolicySnapshot(
                configuration: SigningConfiguration(
                    selection: .native, allowFallback: false,
                    verifyAfterSigning: false),
                presetID: UUID(), presetName: "Strict"))
        let snapshot = policyStore.snapshot()
        XCTAssertEqual(snapshot.configuration.selection, .native)
        XCTAssertFalse(snapshot.configuration.allowFallback)
        XCTAssertTrue(snapshot.configuration.verifyAfterSigning)
        XCTAssertEqual(snapshot.presetName, "Strict")

        policyStore.update(
            SigningPolicySnapshot(
                configuration: SigningConfiguration(selection: .standard),
                presetName: nil))
        XCTAssertEqual(policyStore.snapshot().configuration.selection, .standard)
        XCTAssertNil(policyStore.snapshot().presetID)
    }

    func testPresetDecodeMarksUnknownBackendOrDisabledVerificationInapplicable() throws {
        let id = UUID().uuidString
        let unknown = Data(
            """
            {"id":"\(id)","name":"Unknown","selection":"futureBackend","allowFallback":true,"verifyAfterSigning":true}
            """.utf8)
        let preset = try JSONDecoder().decode(SigningPreset.self, from: unknown)
        XCTAssertFalse(preset.isApplicable)
        XCTAssertEqual(preset.selection, .core)

        let disabled = SigningPreset(
            name: "Unsafe", selection: .native, allowFallback: false,
            verifyAfterSigning: false)
        XCTAssertFalse(disabled.isApplicable)
    }
}
