//
//  AppManagementResolverTests.swift
//  KagiStoreTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStore

final class AppManagementResolverTests: XCTestCase {
    func testResolverSeparatesDownloadLibraryUpdateAndInstallationEvidence() {
        let published = AppManagementFacts(
            bundleIdentifier: "org.example.reader",
            isPublished: true,
            sourceAvailable: true,
            exactDevicePackageAvailable: true)
        let publishedStates = AppManagementStateResolver.resolve(published)
        XCTAssertTrue(publishedStates.contains(.notAcquired))
        XCTAssertTrue(publishedStates.contains(.availableForDownload))

        let ota = AppManagementFacts(
            bundleIdentifier: "org.example.reader",
            isPublished: true,
            sourceAvailable: true,
            exactDevicePackageAvailable: true,
            isInLibrary: true,
            localPackageAvailable: true,
            delivery: .otaHandoffCompleted)
        let otaStates = AppManagementStateResolver.resolve(ota)
        XCTAssertTrue(otaStates.contains(.inLibrary))
        XCTAssertTrue(otaStates.contains(.otaHandoffCompleted))
        XCTAssertFalse(otaStates.contains(.deviceConfirmedInstalled))

        let confirmed = AppManagementFacts(
            bundleIdentifier: "org.example.reader",
            isInLibrary: true,
            deviceConfirmedInstalled: true)
        XCTAssertTrue(
            AppManagementStateResolver.resolve(confirmed).contains(.deviceConfirmedInstalled))
    }

    func testActionEligibilityRequiresInputsAndSeparatesRetryCancelAndReplace() throws {
        let empty = AppManagementFacts(bundleIdentifier: "org.example.reader")
        XCTAssertTrue(AppManagementActionResolver.resolve(empty).isEmpty)

        let available = AppManagementFacts(
            bundleIdentifier: "org.example.reader",
            isPublished: true,
            sourceAvailable: true,
            exactDevicePackageAvailable: true,
            sourceURL: URL(string: "https://feed.example/apps.json"))
        let availableActions = Set(AppManagementActionResolver.resolve(available).map(\.action))
        XCTAssertTrue(availableActions.contains(.get))
        XCTAssertTrue(availableActions.contains(.download))
        XCTAssertTrue(availableActions.contains(.viewDetails))
        XCTAssertTrue(availableActions.contains(.viewSource))
        XCTAssertFalse(availableActions.contains(.sign))
        XCTAssertFalse(availableActions.contains(.open))

        let failed = AppManagementFacts(
            bundleIdentifier: "org.example.reader",
            operation: .failed,
            canRetry: true,
            canCancel: true)
        let failedActions = Set(AppManagementActionResolver.resolve(failed).map(\.action))
        XCTAssertTrue(failedActions.contains(.retry))
        XCTAssertFalse(failedActions.contains(.cancel))

        let queued = AppManagementFacts(
            bundleIdentifier: "org.example.reader",
            operation: .queued,
            canRetry: true,
            canCancel: true)
        let queuedActions = Set(AppManagementActionResolver.resolve(queued).map(\.action))
        XCTAssertTrue(queuedActions.contains(.cancel))
        XCTAssertFalse(queuedActions.contains(.retry))

        let replacement = AppManagementFacts(
            bundleIdentifier: "org.example.reader",
            isInLibrary: true,
            canAddToLibrary: true,
            requiresReplaceConfirmation: true)
        let replaceAction = try XCTUnwrap(
            AppManagementActionResolver.resolve(replacement).first { $0.action == .replacePackage })
        XCTAssertTrue(replaceAction.requiresConfirmation)
    }

    func testSameFactsProduceConsistentActionsForEverySurface() {
        let facts = AppManagementFacts(
            bundleIdentifier: "org.example.reader",
            isPublished: true,
            sourceAvailable: true,
            exactDevicePackageAvailable: true,
            isInLibrary: true,
            localPackageAvailable: true,
            signing: .required,
            hasUpdate: true,
            hasSigningInputs: true,
            hasActivity: true,
            canRemoveFromLibrary: true,
            sourceURL: URL(string: "https://feed.example/apps.json"),
            activityID: UUID().uuidString)

        let storeActions = AppManagementActionResolver.resolve(facts)
        let searchActions = AppManagementActionResolver.resolve(facts)
        let detailActions = AppManagementActionResolver.resolve(facts)
        XCTAssertEqual(storeActions, searchActions)
        XCTAssertEqual(searchActions, detailActions)
        XCTAssertTrue(
            Set(detailActions.map(\.action)).isSuperset(of: [
                .update, .redownload, .sign, .export, .inspectPackage,
                .removeFromLibrary, .viewActivity, .viewSource,
            ]))
        XCTAssertTrue(detailActions.first { $0.action == .removeFromLibrary }?.requiresConfirmation == true)
    }

    func testOperationAndSigningStatesRemainDistinct() {
        let operationCases: [(AppManagementOperation, AppManagementState)] = [
            (.queued, .downloadQueued),
            (.downloading, .downloading),
            (.failed, .downloadFailed),
            (.cancelled, .downloadCancelled),
            (.downloaded, .downloaded),
        ]
        for (operation, expected) in operationCases {
            let facts = AppManagementFacts(
                bundleIdentifier: "org.example.reader", operation: operation)
            XCTAssertTrue(AppManagementStateResolver.resolve(facts).contains(expected))
        }
        let signingStates: [(AppManagementSigning, AppManagementState)] = [
            (.required, .signingRequired),
            (.inProgress, .signingInProgress),
            (.failed, .signingFailed),
            (.signed, .signed),
        ]
        for (signing, expected) in signingStates {
            let facts = AppManagementFacts(
                bundleIdentifier: "org.example.reader", signing: signing)
            XCTAssertTrue(AppManagementStateResolver.resolve(facts).contains(expected))
        }
    }
}
