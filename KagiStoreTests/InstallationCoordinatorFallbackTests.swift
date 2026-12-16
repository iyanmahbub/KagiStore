// Copyright (c) KagiStore. All rights reserved.

import XCTest
@testable import KagiStore

@MainActor
final class InstallationCoordinatorFallbackTests: XCTestCase {
    private enum Failure: LocalizedError, Equatable {
        case afcUnavailable
        case httpsStartup

        var errorDescription: String? {
            switch self {
            case .afcUnavailable: "AFC unavailable"
            case .httpsStartup: "HTTPS listener startup failed"
            }
        }
    }

    func testAFCSuccessDoesNotInvokeHTTPSFallback() async throws {
        var afcCalls = 0
        var httpsCalls = 0
        let route = try await InstallationCoordinator.runAFCThenHTTPS(
            afcAttempt: { afcCalls += 1 },
            httpsAttempt: { httpsCalls += 1 }
        )

        XCTAssertEqual(route, .afcPairingTunnel)
        XCTAssertEqual(afcCalls, 1)
        XCTAssertEqual(httpsCalls, 0)
    }

    func testAFCFailureRunsHTTPSFallbackAndReportsHandoffRoute() async throws {
        var httpsCalls = 0
        var loggedFailure: String?
        let route = try await InstallationCoordinator.runAFCThenHTTPS(
            afcAttempt: { throw Failure.afcUnavailable },
            httpsAttempt: { httpsCalls += 1 },
            onAFCFailure: { loggedFailure = $0 }
        )

        XCTAssertEqual(route, .localHTTPS)
        XCTAssertEqual(httpsCalls, 1)
        XCTAssertEqual(loggedFailure, "AFC unavailable")
    }

    func testHTTPSFailureAfterAFCFailurePropagatesInsteadOfReturningSuccess() async {
        var httpsCalls = 0
        do {
            _ = try await InstallationCoordinator.runAFCThenHTTPS(
                afcAttempt: { throw Failure.afcUnavailable },
                httpsAttempt: {
                    httpsCalls += 1
                    throw Failure.httpsStartup
                }
            )
            XCTFail("Both failed routes must not produce a successful route result")
        } catch let error as Failure {
            XCTAssertEqual(error, .httpsStartup)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
        XCTAssertEqual(httpsCalls, 1)
    }

    func testAFCCancellationDoesNotStartHTTPSFallback() async {
        var httpsCalls = 0
        do {
            _ = try await InstallationCoordinator.runAFCThenHTTPS(
                afcAttempt: { throw CancellationError() },
                httpsAttempt: { httpsCalls += 1 }
            )
            XCTFail("Cancellation must remain terminal")
        } catch is CancellationError {
            // Expected.
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
        XCTAssertEqual(httpsCalls, 0)
    }

    func testNetworkCancellationDoesNotStartHTTPSFallback() async {
        var httpsCalls = 0
        do {
            _ = try await InstallationCoordinator.runAFCThenHTTPS(
                afcAttempt: { throw URLError(.cancelled) },
                httpsAttempt: { httpsCalls += 1 }
            )
            XCTFail("A URL loading cancellation must remain terminal")
        } catch is CancellationError {
            // Expected.
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
        XCTAssertEqual(httpsCalls, 0)
    }

    func testTaskCancellationDuringAFCFailureDoesNotStartHTTPSFallback() async {
        var httpsCalls = 0
        do {
            _ = try await InstallationCoordinator.runAFCThenHTTPS(
                afcAttempt: {
                    withUnsafeCurrentTask { $0?.cancel() }
                    throw Failure.afcUnavailable
                },
                httpsAttempt: { httpsCalls += 1 }
            )
            XCTFail("A cancelled preferred route must not fall back")
        } catch is CancellationError {
            // Expected: the helper checks task cancellation before opening the fallback route.
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
        XCTAssertEqual(httpsCalls, 0)
    }
}
