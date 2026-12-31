//
//  DeviceServiceChannelTests.swift
//  KagiStoreTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

/// A channel whose answers the test writes down in advance.
///
/// Nothing here talks to a device, and nothing here may be read as evidence that a
/// real service behaves this way: it is a recorder with a script.
actor ScriptedDeviceChannel: DeviceServiceChannel {
    enum Step: Sendable {
        case respond(DeviceServiceResponse)
        case fail(DeviceServiceError)
        /// Answers after a delay, so a deadline can be exercised.
        case respondAfter(TimeInterval, DeviceServiceResponse)
        /// Never answers on its own; only cancellation ends it.
        case hang
    }

    private var steps: [Step]
    private(set) var received: [DeviceServiceRequest] = []

    init(_ steps: [Step]) { self.steps = steps }

    func send(_ request: DeviceServiceRequest) async throws -> DeviceServiceResponse {
        received.append(request)
        guard !steps.isEmpty else {
            throw DeviceServiceError.transportFailure("the script ran out")
        }
        let step = steps.removeFirst()
        switch step {
        case .respond(let response):
            return response
        case .fail(let error):
            throw error
        case .respondAfter(let delay, let response):
            try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            return response
        case .hang:
            try await Task.sleep(nanoseconds: 30_000_000_000)
            throw DeviceServiceError.transportFailure("unreachable")
        }
    }

    func requests() -> [DeviceServiceRequest] { received }
}

/// Collects progress callbacks from the coordinator.
///
/// A plain `var` cannot be captured by the `@Sendable` callback, so the test uses a
/// locked box rather than pretending the concurrency rules do not apply.
final class ProgressBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [InstallStage] = []

    func append(_ stage: InstallStage) {
        lock.lock()
        defer { lock.unlock() }
        stored.append(stage)
    }

    var stages: [InstallStage] {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }
}

final class DeviceServiceChannelTests: XCTestCase {

    // MARK: - Fixtures

    private func device(
        _ identifier: String = "00008110-000000000000001E"
    ) -> DeviceRegistry.Device {
        DeviceRegistry.Device(
            identifier: identifier, name: "Test iPhone", transport: .lockdown,
            pairingRecordIDs: ["record-1"])
    }

    private var goodAudit: PairingKeySetAudit.Report {
        PairingKeySetAudit.Report(
            format: .lockdown, presentKeys: ["HostID"], absentOptionalKeys: [], issues: [])
    }

    private func authorization(
        capabilities: DeviceLinkCapabilities = .allKnown,
        linkState: DeviceLinkState? = nil,
        device: DeviceRegistry.Device? = nil,
        audit: PairingKeySetAudit.Report? = nil
    ) throws -> DeviceSessionAuthorization {
        let target = device ?? self.device()
        return try DeviceSessionAuthorization.grant(
            device: target,
            linkState: linkState ?? .ready(udid: target.identifier),
            capabilities: capabilities,
            keySetAudit: audit ?? goodAudit,
            now: Date(timeIntervalSince1970: 1_800_000_000))
    }

    private let installRequest = DeviceServiceRequest(
        service: .installationProxy,
        operation: .installPackage(bundleIdentifier: "app.kagistore.demo", path: "/tmp/a.ipa"))

    // MARK: - Authorisation boundary

    func testALinkThatIsNotReadyAuthorisesNothing() {
        XCTAssertThrowsError(try authorization(linkState: .verifyingPairing)) { error in
            XCTAssertEqual(error as? DeviceServiceError, .notAuthenticated)
        }
        XCTAssertThrowsError(try authorization(linkState: .disconnected)) { error in
            XCTAssertEqual(error as? DeviceServiceError, .notAuthenticated)
        }
    }

    func testALinkThatVerifiedAnotherIdentityAuthorisesNothing() {
        // The link says device B; the caller is holding device A's entry.
        XCTAssertThrowsError(try authorization(linkState: .ready(udid: "OTHER-DEVICE"))) { error in
            XCTAssertEqual(error as? DeviceServiceError, .notAuthenticated)
        }
    }

    func testADeviceWithoutACredentialAuthorisesNothing() {
        let missing = DeviceRegistry.Device(
            identifier: "00008110-000000000000001E", name: "Test iPhone",
            transport: .lockdown, credentialState: .credentialMissing)
        XCTAssertThrowsError(try authorization(device: missing)) { error in
            XCTAssertEqual(error as? DeviceServiceError, .credentialMissing)
        }
    }

    func testAPairingRecordThatFailedItsAuditAuthorisesNothing() {
        let badAudit = PairingKeySetAudit.Report(
            format: .lockdown, presentKeys: [], absentOptionalKeys: [],
            issues: [.duplicateKey("HostID")])
        XCTAssertThrowsError(try authorization(audit: badAudit)) { error in
            XCTAssertEqual(
                error as? DeviceServiceError, .credentialUnusable([.duplicateKey("HostID")]))
        }
    }

    func testASessionThatNegotiatedNothingAuthorisesNothing() {
        XCTAssertThrowsError(try authorization(capabilities: [])) { error in
            XCTAssertEqual(
                error as? DeviceServiceError,
                .capabilityNotNegotiated(DeviceLinkCapabilities(rawValue: 0)))
        }
    }

    func testARequestNeedingACapabilityTheSessionLacksIsRefused() throws {
        let session = try authorization(capabilities: .listInstalledApps)
        XCTAssertThrowsError(try session.checkAuthorization(for: installRequest)) { error in
            XCTAssertEqual(
                error as? DeviceServiceError,
                .capabilityNotNegotiated(DeviceLinkCapabilities.installPackage))
        }
    }

    func testAnUnauthorisedRequestNeverReachesTheChannel() async throws {
        let channel = ScriptedDeviceChannel([
            .respond(
                DeviceServiceResponse(
                    payload: .installed(bundleIdentifier: "app.kagistore.demo")))
        ])
        let coordinator = DeviceServiceCoordinator(
            channel: channel, authorization: try authorization(capabilities: .listInstalledApps))
        do {
            _ = try await coordinator.perform(installRequest)
            XCTFail("the request must be refused before it is sent")
        } catch {
            XCTAssertEqual(
                error as? DeviceServiceError,
                .capabilityNotNegotiated(DeviceLinkCapabilities.installPackage))
        }
        let sent = await channel.requests()
        XCTAssertTrue(sent.isEmpty)
    }

    // MARK: - Successful calls

    func testAnInstallReportsOnlyTheCapabilityItDemonstrated() async throws {
        let channel = ScriptedDeviceChannel([
            .respond(
                DeviceServiceResponse(
                    payload: .installed(bundleIdentifier: "app.kagistore.demo"), deviceMessage: "OK"))
        ])
        let coordinator = DeviceServiceCoordinator(
            channel: channel, authorization: try authorization(),
            now: { Date(timeIntervalSince1970: 1_800_000_500) })
        let box = ProgressBox()
        let attempt = try await coordinator.perform(installRequest) { progress in
            box.append(progress.stage)
        }
        let stages = box.stages
        XCTAssertEqual(attempt.outcome, .installed(bundleIdentifier: "app.kagistore.demo"))
        XCTAssertEqual(stages, [.delivering, .finished])
        XCTAssertEqual(
            attempt.observedCapabilities,
            DeviceRegistry.Capabilities(installs: true))
        XCTAssertEqual(attempt.completedAt, Date(timeIntervalSince1970: 1_800_000_500))
    }

    func testAListIsPassedThroughWithItsContents() async throws {
        let channel = ScriptedDeviceChannel([
            .respond(
                DeviceServiceResponse(
                    payload: .applications([
                        DeviceApplication(bundleIdentifier: "app.one", version: "1.0", name: "One"),
                        DeviceApplication(bundleIdentifier: "app.two"),
                    ])))
        ])
        let coordinator = DeviceServiceCoordinator(
            channel: channel, authorization: try authorization())
        let attempt = try await coordinator.perform(
            DeviceServiceRequest(service: .installationProxy, operation: .listApplications))
        XCTAssertEqual(
            attempt.outcome,
            .applications([
                DeviceApplication(bundleIdentifier: "app.one", version: "1.0", name: "One"),
                DeviceApplication(bundleIdentifier: "app.two"),
            ]))
        XCTAssertTrue(attempt.observedCapabilities.isUnobserved)
    }

    func testAProfileInstallRecordsOnlyTheProfileCapability() async throws {
        let channel = ScriptedDeviceChannel([
            .respond(
                DeviceServiceResponse(
                    payload: .profileInstalled(profileIdentifier: "PROFILE-UUID")))
        ])
        let coordinator = DeviceServiceCoordinator(
            channel: channel, authorization: try authorization())
        let attempt = try await coordinator.perform(
            DeviceServiceRequest(service: .misagent, operation: .installProfile(bytes: Data([0x01]))))
        XCTAssertEqual(attempt.outcome, .profileInstalled(profileIdentifier: "PROFILE-UUID"))
        XCTAssertEqual(
            attempt.observedCapabilities, DeviceRegistry.Capabilities(profileInstall: true))
    }

    // MARK: - Refusals

    func testAnInstallThatNamesAnotherBundleIsMalformed() async throws {
        let channel = ScriptedDeviceChannel([
            .respond(
                DeviceServiceResponse(
                    payload: .installed(bundleIdentifier: "app.somebody.else")))
        ])
        let coordinator = DeviceServiceCoordinator(
            channel: channel, authorization: try authorization())
        do {
            _ = try await coordinator.perform(installRequest)
            XCTFail("a different bundle identifier is not this install")
        } catch let error as DeviceServiceError {
            guard case .malformedResponse = error else {
                return XCTFail("expected a malformed response, got \(error)")
            }
        }
    }

    func testAnAnswerOfTheWrongShapeIsMalformed() async throws {
        let channel = ScriptedDeviceChannel([.respond(DeviceServiceResponse(payload: .applications([])))])
        let coordinator = DeviceServiceCoordinator(
            channel: channel, authorization: try authorization())
        do {
            _ = try await coordinator.perform(installRequest)
            XCTFail("a list is not an install")
        } catch let error as DeviceServiceError {
            guard case .malformedResponse = error else {
                return XCTFail("expected a malformed response, got \(error)")
            }
        }
    }

    func testAListEntryWithoutAnIdentifierIsMalformed() async throws {
        let channel = ScriptedDeviceChannel([
            .respond(
                DeviceServiceResponse(
                    payload: .applications([
                        DeviceApplication(bundleIdentifier: "  ")
                    ])))
        ])
        let coordinator = DeviceServiceCoordinator(
            channel: channel, authorization: try authorization())
        do {
            _ = try await coordinator.perform(
                DeviceServiceRequest(service: .installationProxy, operation: .listApplications))
            XCTFail("an application without an identifier is not a list")
        } catch let error as DeviceServiceError {
            guard case .malformedResponse = error else {
                return XCTFail("expected a malformed response, got \(error)")
            }
        }
    }

    func testADeviceRefusalKeepsTheDevicesWords() async throws {
        let channel = ScriptedDeviceChannel([.fail(.deviceRefused("ApplicationVerificationFailed"))])
        let coordinator = DeviceServiceCoordinator(
            channel: channel, authorization: try authorization())
        do {
            _ = try await coordinator.perform(installRequest)
            XCTFail("a refusal is a failure")
        } catch let error as DeviceServiceError {
            XCTAssertEqual(error, .deviceRefused("ApplicationVerificationFailed"))
        }
    }

    // MARK: - Deadlines and cancellation

    func testADeviceThatNeverAnswersHitsTheDeadline() async throws {
        let channel = ScriptedDeviceChannel([.hang])
        let coordinator = DeviceServiceCoordinator(
            channel: channel, authorization: try authorization())
        let request = DeviceServiceRequest(
            service: .installationProxy,
            operation: .installPackage(bundleIdentifier: nil, path: "/tmp/a.ipa"),
            timeout: 0.05)
        do {
            _ = try await coordinator.perform(request)
            XCTFail("a hung call must time out")
        } catch let error as DeviceServiceError {
            guard case .timedOut = error else {
                return XCTFail("expected a timeout, got \(error)")
            }
        }
    }

    func testCancellingTheTaskEndsTheCall() async throws {
        let channel = ScriptedDeviceChannel([.hang])
        let coordinator = DeviceServiceCoordinator(
            channel: channel, authorization: try authorization())
        let request = DeviceServiceRequest(
            service: .installationProxy,
            operation: .installPackage(bundleIdentifier: nil, path: "/tmp/a.ipa"),
            timeout: 30)
        let task = Task { try await coordinator.perform(request) }
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("a cancelled call must not return a result")
        } catch let error as DeviceServiceError {
            XCTAssertEqual(error, .cancelled)
        } catch {
            XCTFail("expected a cancellation error, got \(error)")
        }
    }

    // MARK: - Registry integration

    func testASuccessfulAttemptRecordsOnlyWhatItObserved() async throws {
        let channel = ScriptedDeviceChannel([
            .respond(
                DeviceServiceResponse(
                    payload: .installed(bundleIdentifier: "app.kagistore.demo")))
        ])
        let target = device()
        let coordinator = DeviceServiceCoordinator(
            channel: channel, authorization: try authorization(device: target),
            now: { Date(timeIntervalSince1970: 1_800_000_600) })
        let attempt = try await coordinator.perform(installRequest)

        var registry = DeviceRegistry()
        registry.learn(record: record(for: target.identifier))
        let id = registry.devices[0].id
        registry.record(attempt: attempt, for: id, succeeded: true)
        XCTAssertEqual(registry.devices[0].capabilities.installs, true)
        XCTAssertEqual(registry.devices[0].capabilities.jit, false)
        XCTAssertEqual(registry.devices[0].lastSuccessfulConnection, attempt.completedAt)
    }

    func testAFailedAttemptCannotGrantOrEraseACapability() async throws {
        var registry = DeviceRegistry()
        registry.learn(record: record(for: "00008110-000000000000001E"))
        let id = registry.devices[0].id
        registry.record(
            attempt: id, at: Date(timeIntervalSince1970: 1_800_000_100), succeeded: true,
            observed: DeviceRegistry.Capabilities(installs: true, jit: true))

        let failed = DeviceServiceAttempt(
            outcome: .installed(bundleIdentifier: "app.kagistore.demo"),
            observedCapabilities: DeviceRegistry.Capabilities(profileInstall: true),
            completedAt: Date(timeIntervalSince1970: 1_800_000_200))
        registry.record(attempt: failed, for: id, succeeded: false)

        XCTAssertEqual(registry.devices[0].capabilities.installs, true)
        XCTAssertEqual(registry.devices[0].capabilities.profileInstall, false)
        XCTAssertEqual(registry.devices[0].lastAttempt, Date(timeIntervalSince1970: 1_800_000_200))
        XCTAssertEqual(
            registry.devices[0].lastSuccessfulConnection,
            Date(timeIntervalSince1970: 1_800_000_100))
    }

    func testAnAttemptForOneDeviceLeavesAnotherUntouched() async throws {
        var registry = DeviceRegistry()
        registry.learn(record: record(for: "DEVICE-A"))
        registry.learn(record: record(for: "DEVICE-B"))
        let first = registry.devices[0].id
        let second = registry.devices[1].id

        let attempt = DeviceServiceAttempt(
            outcome: .installed(bundleIdentifier: "app.kagistore.demo"),
            observedCapabilities: DeviceRegistry.Capabilities(installs: true),
            completedAt: Date(timeIntervalSince1970: 1_800_000_700))
        registry.record(attempt: attempt, for: first, succeeded: true)

        XCTAssertEqual(registry.device(id: first)?.capabilities.installs, true)
        XCTAssertEqual(registry.device(id: second)?.capabilities.isUnobserved, true)
        XCTAssertEqual(registry.device(id: second)?.lastAttempt, nil)
    }

    // MARK: - Helpers

    private func record(for identifier: String) -> PairingRecord {
        PairingRecord(
            deviceUDID: identifier, deviceName: "Test iPhone",
            createdAt: Date(timeIntervalSince1970: 1_800_000_000),
            payload: Data("payload".utf8))
    }
}
