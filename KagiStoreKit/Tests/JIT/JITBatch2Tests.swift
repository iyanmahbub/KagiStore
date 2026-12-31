//
//  JITBatch2Tests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest

@testable import KagiStoreKit

private let origin = Date(timeIntervalSinceReferenceDate: 0)

private func at(_ seconds: TimeInterval) -> Date { origin.addingTimeInterval(seconds) }

/// TXM devices take the universal path; older ones do not.
final class JITSessionEngineTests: XCTestCase {
    func testAutoResolvesByDeviceClass() {
        XCTAssertEqual(JITSessionEngine.resolve(mode: .auto, device: .txm), .universal)
        XCTAssertEqual(JITSessionEngine.resolve(mode: .auto, device: .arm64e), .legacy)
        XCTAssertEqual(JITSessionEngine.resolve(mode: .auto, device: .legacy), .legacy)
        XCTAssertNil(JITSessionEngine.resolve(mode: .auto, device: .unknown))
        XCTAssertNil(JITSessionEngine.resolve(mode: .legacy, device: .txm))
        XCTAssertNil(JITSessionEngine.resolve(mode: .maciOS, device: .txm))
        XCTAssertEqual(JITSessionEngine.resolve(mode: .maciOS, device: .arm64e), .maciOS)
        XCTAssertEqual(JITSessionEngine.resolve(mode: .geode, device: .legacy), .geode)
    }

    func testAModeThatCannotWorkIsRefusedWithTheDeviceClass() {
        var engine = JITSessionEngine()
        engine.reduce(.prepare(mode: .legacy, device: .txm), now: origin)
        XCTAssertEqual(engine.phase, .failed(.unsupportedMode(mode: .legacy, device: .txm)))
        XCTAssertTrue(engine.canRetryWithAnotherMode)
        XCTAssertEqual(engine.statusText, "Legacy does not work on a txm device")
    }

    func testTheHappyPathWalksThroughAttachAndRun() {
        var engine = JITSessionEngine()
        engine.reduce(.prepare(mode: .auto, device: .txm), now: origin)
        XCTAssertEqual(engine.phase, .preparing(mode: .universal, device: .txm))
        engine.reduce(.attachStarted, now: origin)
        XCTAssertEqual(engine.phase, .attaching(mode: .universal))
        engine.reduce(.attached(pid: 42), now: at(5))
        XCTAssertEqual(engine.phase, .attached(pid: 42))
        XCTAssertEqual(engine.trackedProcesses[42], "app")
        engine.reduce(.running(pid: 42), now: at(6))
        XCTAssertEqual(engine.phase, .running(pid: 42))
        XCTAssertEqual(engine.statusText, "JIT enabled (pid 42)")
    }

    func testAnAttachThatNeverLandsTimesOut() {
        var engine = JITSessionEngine(attachTimeout: 20)
        engine.reduce(.prepare(mode: .auto, device: .arm64e), now: origin)
        engine.reduce(.attachStarted, now: origin)
        engine.reduce(.tick(at(19)), now: at(19))
        XCTAssertEqual(engine.phase, .attaching(mode: .legacy))
        engine.reduce(.tick(at(21)), now: at(21))
        XCTAssertEqual(engine.phase, .failed(.attachTimedOut))
        XCTAssertTrue(engine.canRetryWithAnotherMode)
    }

    func testARefusedDebuggerKeepsTheReasonAndIsRetryable() {
        var engine = JITSessionEngine()
        engine.reduce(.prepare(mode: .universal, device: .txm), now: origin)
        engine.reduce(.attachStarted, now: origin)
        engine.reduce(.debuggerRefused("device locked"), now: origin)
        XCTAssertEqual(engine.phase, .failed(.debuggerRefused("device locked")))
        XCTAssertTrue(engine.canRetryWithAnotherMode)
        XCTAssertTrue(engine.statusText.contains("device locked"), engine.statusText)
    }

    func testRetryableAttachFailureCanStartAnotherMode() {
        var engine = JITSessionEngine()
        engine.reduce(.prepare(mode: .universal, device: .txm), now: origin)
        engine.reduce(.attachStarted, now: origin)
        engine.reduce(.debuggerRefused("unsupported attach path"), now: at(1))
        XCTAssertTrue(engine.canRetryWithAnotherMode)

        engine.reduce(.prepare(mode: .legacy, device: .arm64e), now: at(2))
        XCTAssertEqual(engine.phase, .preparing(mode: .legacy, device: .arm64e))
        engine.reduce(.attachStarted, now: at(2))
        engine.reduce(.attached(pid: 77), now: at(3))
        engine.reduce(.running(pid: 77), now: at(4))
        XCTAssertEqual(engine.phase, .running(pid: 77))
    }

    func testNonRetryableFailureCannotRestartSession() {
        var engine = JITSessionEngine()
        engine.reduce(.prepare(mode: .auto, device: .txm), now: origin)
        engine.reduce(.attachStarted, now: origin)
        engine.reduce(.attached(pid: 8), now: at(1))
        engine.reduce(.running(pid: 8), now: at(2))
        engine.reduce(.tick(at(100)), now: at(100))
        XCTAssertEqual(engine.phase, .failed(.keepAliveExpired))
        engine.reduce(.prepare(mode: .auto, device: .txm), now: at(101))
        XCTAssertEqual(engine.phase, .failed(.keepAliveExpired))
    }

    func testKeepAliveExpiryOnlyAppliesOnceRunning() {
        var engine = JITSessionEngine(keepAliveInterval: 45)
        engine.reduce(.prepare(mode: .auto, device: .txm), now: origin)
        engine.reduce(.attachStarted, now: origin)
        engine.reduce(.tick(at(200)), now: at(200))
        XCTAssertEqual(engine.phase, .failed(.attachTimedOut), "the attach timed out, not the run")

        var running = JITSessionEngine(keepAliveInterval: 45)
        running.reduce(.prepare(mode: .auto, device: .txm), now: origin)
        running.reduce(.attachStarted, now: origin)
        running.reduce(.attached(pid: 7), now: at(1))
        running.reduce(.running(pid: 7), now: at(2))
        running.reduce(.keepAliveRenewed(at: at(40)), now: at(40))
        running.reduce(.tick(at(60)), now: at(60))
        XCTAssertEqual(running.phase, .running(pid: 7))
        running.reduce(.tick(at(90)), now: at(90))
        XCTAssertEqual(running.phase, .failed(.keepAliveExpired))
        XCTAssertFalse(running.canRetryWithAnotherMode)
    }

    func testAnAppThatExitsTakesTheSessionWithIt() {
        var engine = JITSessionEngine()
        engine.reduce(.prepare(mode: .auto, device: .txm), now: origin)
        engine.reduce(.attachStarted, now: origin)
        engine.reduce(.attached(pid: 9), now: origin)
        engine.reduce(.running(pid: 9), now: origin)
        engine.reduce(.appExited(pid: 9), now: at(3))
        XCTAssertEqual(engine.phase, .failed(.appNotRunning))
        XCTAssertTrue(engine.trackedProcesses.isEmpty)
    }

    func testCancellingStopsLateCallbacks() {
        var engine = JITSessionEngine()
        engine.reduce(.prepare(mode: .auto, device: .txm), now: origin)
        engine.reduce(.attachStarted, now: origin)
        engine.reduce(.cancel, now: origin)
        XCTAssertEqual(engine.phase, .cancelled)
        XCTAssertNil(engine.keepAliveRenewedAt)
        engine.reduce(.attached(pid: 1), now: origin)
        XCTAssertEqual(engine.phase, .cancelled, "a late attach cannot revive a cancelled session")
    }

    func testOnlyJavaScriptScriptsAreRegisteredAndTheCapHolds() {
        var engine = JITSessionEngine()
        XCTAssertThrowsError(try engine.registerScript(name: "hook.dylib", bytes: 10))
        XCTAssertThrowsError(try engine.registerScript(name: "empty.js", bytes: 0))
        XCTAssertThrowsError(
            try engine.registerScript(name: "big.js", bytes: JITSessionEngine.maximumScriptBytes + 1))
        XCTAssertNoThrow(try engine.registerScript(name: "hook.js", bytes: 20))
        XCTAssertNoThrow(try engine.registerScript(name: "hook.js", bytes: 20))
        XCTAssertEqual(engine.scripts, ["hook.js"])
        for index in 1..<JITSessionEngine.maximumScripts {
            XCTAssertNoThrow(try engine.registerScript(name: "s\(index).js", bytes: 1))
        }
        XCTAssertThrowsError(try engine.registerScript(name: "extra.js", bytes: 1))
        XCTAssertEqual(engine.scripts.count, JITSessionEngine.maximumScripts)
    }

    func testEveryFailureExplainsItselfAndItsRecovery() {
        let failures: [JITSessionEngine.Failure] = [
            .unsupportedMode(mode: .legacy, device: .txm), .attachTimedOut,
            .debuggerRefused("no"), .appNotRunning, .keepAliveExpired, .scriptRejected("no"),
        ]
        for failure in failures {
            XCTAssertFalse(failure.title.isEmpty)
            XCTAssertFalse(failure.recovery.isEmpty)
        }
    }
}

/// LiveContainer installs by URL scheme, newest variant first.
final class LiveContainerBridgeTests: XCTestCase {
    private let bridge = LiveContainerBridge()
    private let archive = URL(fileURLWithPath: "/docs/Example 1.2.ipa")

    func testTheNewestInstalledVariantIsPreferred() {
        XCTAssertEqual(
            LiveContainerBridge.preferredVariant(installedSchemes: ["livecontainer"]), .v1)
        XCTAssertEqual(
            LiveContainerBridge.preferredVariant(
                installedSchemes: [
                    LiveContainerBridge.Variant.v2.scheme, LiveContainerBridge.Variant.v3.scheme,
                ]), .v3)
        XCTAssertNil(LiveContainerBridge.preferredVariant(installedSchemes: ["nope"]))
        XCTAssertEqual(LiveContainerBridge.Variant.allCases.count, 3)
    }

    func testTheHandoffURLCarriesTheArchiveAndCallback() throws {
        let handoff = try bridge.handoff(
            archiveURL: archive, installedSchemes: [LiveContainerBridge.Variant.v2.scheme])
        XCTAssertEqual(handoff.variant, .v2)
        let url = try XCTUnwrap(handoff.url)
        XCTAssertTrue(url.absoluteString.hasPrefix("livecontainer://install?url="))
        let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
        XCTAssertEqual(
            components.queryItems?.first(where: { $0.name == "url" })?.value,
            archive.absoluteString)
        XCTAssertEqual(
            components.queryItems?.first(where: { $0.name == "callback" })?.value,
            "kagistore")
    }

    func testNestedHTTPSPackageURLRemainsOneQueryValue() throws {
        let packageURL = try XCTUnwrap(
            URL(string: "https://127.0.0.1:47616/app.ipa?token=abc123"))
        let handoff = try bridge.handoff(
            archiveURL: packageURL,
            installedSchemes: [LiveContainerBridge.Variant.v3.scheme])
        let url = try XCTUnwrap(handoff.url)
        let components = try XCTUnwrap(
            URLComponents(url: url, resolvingAgainstBaseURL: false))
        XCTAssertEqual(
            components.queryItems?.first(where: { $0.name == "url" })?.value,
            packageURL.absoluteString)
    }

    func testCredentialBearingHTTPSAndUnsafeCallbackAreRefused() throws {
        let credentialURL = try XCTUnwrap(
            URL(string: "https://user:secret@example.com/app.ipa"))
        XCTAssertThrowsError(
            try bridge.handoff(
                archiveURL: credentialURL,
                installedSchemes: [LiveContainerBridge.Variant.v1.scheme])
        ) { error in
            XCTAssertEqual(error as? LiveContainerBridge.Failure, .handoffURLUnavailable)
        }

        XCTAssertThrowsError(
            try bridge.handoff(
                archiveURL: archive,
                installedSchemes: [LiveContainerBridge.Variant.v1.scheme],
                callbackScheme: "kagistore&unexpected=true")
        ) { error in
            XCTAssertEqual(error as? LiveContainerBridge.Failure, .handoffURLUnavailable)
        }
    }

    func testMissingContainersAndNonIPAsAreRefused() {
        XCTAssertThrowsError(try bridge.handoff(archiveURL: archive, installedSchemes: [])) {
            error in
            XCTAssertEqual(error as? LiveContainerBridge.Failure, .noContainerInstalled)
        }
        XCTAssertThrowsError(
            try bridge.handoff(
                archiveURL: URL(fileURLWithPath: "/docs/notes.zip"),
                installedSchemes: [LiveContainerBridge.Variant.v1.scheme])
        ) { error in
            XCTAssertEqual(
                error as? LiveContainerBridge.Failure, .notAnIPA("notes.zip"))
        }
    }

    func testTheInventoryIsBuiltFromContainerManifests() {
        let guests = LiveContainerBridge.inventory(from: [
            GuestAppManifest(
                bundleIdentifier: "com.example.one", displayName: "One",
                hostContainer: "livecontainer")
        ])
        XCTAssertEqual(guests.map(\.bundleIdentifier), ["com.example.one"])
        XCTAssertEqual(guests.first?.hostContainer, "livecontainer")
    }
}

/// Secrets never leave the app inside a handoff link.
final class SignInCourierTests: XCTestCase {
    func testOnlyFingerprintsAndProfileUUIDsAreShareable() {
        XCTAssertTrue(SignInCourierHandoff.Entry.Kind.certificateFingerprint.isShareable)
        XCTAssertTrue(SignInCourierHandoff.Entry.Kind.profileUUID.isShareable)
        XCTAssertFalse(SignInCourierHandoff.Entry.Kind.accountTokenReference.isShareable)
        XCTAssertFalse(SignInCourierHandoff.Entry.Kind.anisetteIdentityReference.isShareable)
        XCTAssertFalse(SignInCourierHandoff.Entry.Kind.maskedAccount.isShareable)
    }

    func testALinkIsOnlyBuiltWhenNoEntryIsSecret() throws {
        let safe = SignInCourierHandoff(
            target: .sideStore,
            entries: [.init(kind: .certificateFingerprint, value: "AB:CD")], createdAt: origin)
        try safe.validate(at: origin)
        let url = try XCTUnwrap(safe.url(at: origin))
        XCTAssertFalse(url.absoluteString.contains("AB:CD"), "the fingerprint stays in the app")

        let leaky = SignInCourierHandoff(
            target: .altStore,
            entries: [
                .init(kind: .certificateFingerprint, value: "AB:CD"),
                .init(kind: .accountTokenReference, value: "tok"),
            ], createdAt: origin)
        XCTAssertThrowsError(try leaky.validate(at: origin)) { error in
            XCTAssertEqual(error as? SignInCourierHandoff.Failure, .secretInLink)
        }
        XCTAssertNil(leaky.url(at: origin))
    }

    func testAHandoffExpiresAfterSevenDays() {
        let day: TimeInterval = 24 * 60 * 60
        XCTAssertEqual(SignInCourierHandoff.lifetime, 7 * day)
        let handoff = SignInCourierHandoff(
            target: .liveContainer, entries: [.init(kind: .profileUUID, value: "ABC")],
            createdAt: origin)
        XCTAssertFalse(handoff.hasExpired(at: at(6 * day)))
        XCTAssertTrue(handoff.hasExpired(at: at(7 * day)))
        XCTAssertEqual(handoff.remaining(at: at(6 * day)), day)
        XCTAssertThrowsError(try handoff.validate(at: at(8 * day))) { error in
            XCTAssertEqual(error as? SignInCourierHandoff.Failure, .expired)
        }
    }

    func testTheStoreKeepsOneHandoffPerTargetAndPurgesExpiredOnes() {
        let day: TimeInterval = 24 * 60 * 60
        var store = SignInCourierStore()
        store.add(
            SignInCourierHandoff(
                target: .sideStore, entries: [.init(kind: .profileUUID, value: "A")],
                createdAt: origin), now: origin)
        store.add(
            SignInCourierHandoff(
                target: .sideStore, entries: [.init(kind: .profileUUID, value: "B")],
                createdAt: at(60)), now: at(60))
        XCTAssertEqual(store.current.count, 1)
        XCTAssertEqual(store.handoff(for: .sideStore)?.entries.first?.value, "B")
        XCTAssertNil(store.handoff(for: .liveContainer))
        XCTAssertEqual(store.purgeExpired(now: at(7 * day + 120)), 1)
        XCTAssertTrue(store.current.isEmpty)
    }
}
