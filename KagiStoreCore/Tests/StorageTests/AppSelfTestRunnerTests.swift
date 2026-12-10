// Copyright (c) KagiStore. All rights reserved.

import Foundation
import Storage
import XCTest

final class AppSelfTestRunnerTests: XCTestCase {
    func testChecksRunSequentiallyAndStreamInRegistrationOrder() async {
        let runner = AppSelfTestRunner(checks: [
            AppSelfTestCheck(name: "first") { "ready" },
            AppSelfTestCheck(name: "offline", statusOnSuccess: .warning) { "network unavailable" },
            AppSelfTestCheck(name: "second") { "complete" }
        ])

        var results: [AppSelfTestResult] = []
        for await result in await runner.run() {
            results.append(result)
        }

        XCTAssertEqual(results.map(\.name), ["first", "offline", "second"])
        XCTAssertEqual(results.map(\.status), [.pass, .warning, .pass])
        XCTAssertTrue(results.allSatisfy { $0.elapsedMilliseconds >= 0 })
        XCTAssertEqual(results.map(\.diagnostic), ["ready", "network unavailable", "complete"])
    }

    func testThrownErrorProducesFailureWithExactDiagnostic() async {
        let runner = AppSelfTestRunner(checks: [
            AppSelfTestCheck(name: "broken") { throw SelfTestFailure.fixture }
        ])

        var result: AppSelfTestResult?
        for await item in await runner.run() {
            result = item
        }

        XCTAssertEqual(result?.status, .fail)
        XCTAssertEqual(result?.diagnostic, String(reflecting: SelfTestFailure.fixture))
    }

    private enum SelfTestFailure: Error {
        case fixture
    }
}
