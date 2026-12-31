//
//  CorePipelineExecutionTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

private let hybridContractResult = SigningResult(
    outputURL: URL(fileURLWithPath: "/tmp/not-a-cryptographic-fixture.ipa"),
    bundleIdentifier: "com.example.contract",
    signedImageCount: 0,
    profileUUID: "test-profile",
    duration: 0)

/// A requirement `SigningCapabilities.baseline` does not satisfy.
///
/// `.baseline` already contains `.deepVerification`, so asking for
/// `[.baseline, .deepVerification]` never opened the capability gap these
/// tests describe: the Core backend looked capable and ran. `.metadataEdits`
/// is the part of the full capability set `.baseline` leaves out, so a request
/// that adds it exercises the real transition.
private let beyondBaseline: SigningCapabilities = [.baseline, .metadataEdits]

/// These tests exercise only the capability transition/reporting boundary.
/// Cryptographic acceptance is covered by the production signer and verifier
/// tests; no test here treats a mock signature as cryptographically valid.
final class CorePipelineExecutionTests: XCTestCase {
    private actor InvocationCounter {
        private var value = 0

        func increment() { value += 1 }
        func count() -> Int { value }
    }

    func testCoreRuntimeFailureNeverStartsStandard() async {
        let nativeCalls = InvocationCounter()
        let standardCalls = InvocationCounter()
        do {
            _ = try await CoreSigner.runCorePipeline(
                required: .baseline,
                coreCapabilities: .baseline,
                standardCapabilities: .baseline,
                allowStandardFallback: true,
                coreOperation: {
                    await nativeCalls.increment()
                    throw StoreError.signingFailed("native authorization failed")
                },
                standardOperation: {
                    await standardCalls.increment()
                    return hybridContractResult
                })
            XCTFail("Core runtime failure must be terminal")
        } catch let failure as SigningRunFailure {
            XCTAssertEqual(failure.attemptedBackends, [.core])
            XCTAssertEqual(failure.executedBackend, .core)
            XCTAssertEqual(failure.failures.count, 1)
            XCTAssertTrue(failure.failures[0].contains("native authorization failed"))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
        let nativeCount = await nativeCalls.count()
        let standardCount = await standardCalls.count()
        XCTAssertEqual(nativeCount, 1)
        XCTAssertEqual(standardCount, 0)
    }

    func testCapabilityFallbackRunsStandardAndReportsItsIdentity() async throws {
        let required: SigningCapabilities = beyondBaseline
        let coreCapabilities: SigningCapabilities = .baseline
        let standardCapabilities: SigningCapabilities = beyondBaseline
        let nativeCalls = InvocationCounter()
        let standardCalls = InvocationCounter()

        let result = try await CoreSigner.runCorePipeline(
            required: required,
            coreCapabilities: nativeCapabilities,
            standardCapabilities: standardCapabilities,
            allowStandardFallback: true,
            coreOperation: {
                await nativeCalls.increment()
                return hybridContractResult
            },
            standardOperation: {
                await standardCalls.increment()
                return hybridContractResult
            })

        XCTAssertEqual(result.executedBackendID, SigningBackendSelection.standard.rawValue)
        XCTAssertEqual(result.executedBackendName, SigningBackendSelection.standard.displayName)
        let nativeCount = await nativeCalls.count()
        let standardCount = await standardCalls.count()
        XCTAssertEqual(nativeCount, 0, "Core rejected this request before execution")
        XCTAssertEqual(standardCount, 1)
    }

    func testDisabledFallbackFailsBeforeEitherEngineStarts() async {
        let calls = InvocationCounter()
        do {
            _ = try await CoreSigner.runCorePipeline(
                required: beyondBaseline,
                coreCapabilities: .baseline,
                standardCapabilities: beyondBaseline,
                allowStandardFallback: false,
                coreOperation: {
                    await calls.increment()
                    return hybridContractResult
                },
                standardOperation: {
                    await calls.increment()
                    return hybridContractResult
                })
            XCTFail("Disabled fallback must fail closed")
        } catch let failure as SigningRunFailure {
            XCTAssertNil(failure.executedBackend)
            XCTAssertTrue(failure.failures.contains { $0.contains("fallback is disabled") })
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
        let count = await calls.count()
        XCTAssertEqual(count, 0)
    }

    func testUnsupportedByBothBackendsReportsBothCapabilityRejections() async {
        let calls = InvocationCounter()
        let unsupported: SigningCapabilities = beyondBaseline
        do {
            _ = try await CoreSigner.runCorePipeline(
                required: unsupported,
                coreCapabilities: .baseline,
                standardCapabilities: .baseline,
                allowStandardFallback: true,
                coreOperation: {
                    await calls.increment()
                    return hybridContractResult
                },
                standardOperation: {
                    await calls.increment()
                    return hybridContractResult
                })
            XCTFail("No compatible Core or Standard backend must fail closed")
        } catch let failure as SigningRunFailure {
            XCTAssertNil(failure.executedBackend)
            XCTAssertEqual(failure.failures.count, 2)
            XCTAssertTrue(failure.failures[0].contains("Core capability negotiation"))
            XCTAssertTrue(failure.failures[1].contains("Standard capability negotiation"))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
        let count = await calls.count()
        XCTAssertEqual(count, 0)
    }

    func testFallbackFailurePreservesNativeAndStandardCauses() async {
        let standardCalls = InvocationCounter()
        do {
            _ = try await CoreSigner.runCorePipeline(
                required: beyondBaseline,
                coreCapabilities: .baseline,
                standardCapabilities: beyondBaseline,
                allowStandardFallback: true,
                coreOperation: { hybridContractResult },
                standardOperation: {
                    await standardCalls.increment()
                    throw StoreError.profileUnavailable("profile rejected the bundle")
                })
            XCTFail("The Standard failure must be terminal")
        } catch let failure as SigningRunFailure {
            XCTAssertEqual(failure.attemptedBackends, [.core, .standard])
            XCTAssertEqual(failure.executedBackend, .standard)
            XCTAssertEqual(failure.failures.count, 2)
            XCTAssertTrue(failure.failures[0].contains("Core capability negotiation"))
            XCTAssertTrue(failure.failures[1].contains("profile rejected the bundle"))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
        let count = await standardCalls.count()
        XCTAssertEqual(count, 1)
    }

    func testCancellationDuringTransitionNeverStartsStandard() async {
        let standardCalls = InvocationCounter()
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await CoreSigner.runCorePipeline(
                required: beyondBaseline,
                coreCapabilities: .baseline,
                standardCapabilities: beyondBaseline,
                allowStandardFallback: true,
                coreOperation: { hybridContractResult },
                standardOperation: {
                    await standardCalls.increment()
                    return hybridContractResult
                })
        }
        do {
            _ = try await task.value
            XCTFail("Cancelled transition must not execute Standard")
        } catch is CancellationError {
            // Expected.
        } catch {
            XCTFail("Expected cancellation, got \(error)")
        }
        let count = await standardCalls.count()
        XCTAssertEqual(count, 0)
    }
}
