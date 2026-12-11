// Copyright (c) KagiStore. All rights reserved.

import Foundation
import XCTest
@testable import Storage

final class AppSelfTestRunnerTests: XCTestCase {
    func testFailureReportContainsSourceAndNSErrorRootCause() async {
        let check = AppSelfTestCheck(
            name: "Fixture failure",
            sourceFile: "Fixture.swift",
            sourceLine: 42,
            sourceFunction: "probe()"
        ) {
            throw NSError(domain: "fixture.domain", code: 73)
        }
        let runner = AppSelfTestRunner(checks: [check])
        var output: AppSelfTestResult?
        for await result in await runner.run() {
            output = result
        }

        XCTAssertEqual(output?.status, .fail)
        XCTAssertTrue(output?.diagnostic.contains("Fixture.swift:42") == true)
        XCTAssertTrue(output?.diagnostic.contains("function=probe()") == true)
        XCTAssertTrue(output?.diagnostic.contains("NSError domain=fixture.domain code=73") == true)
    }
}
