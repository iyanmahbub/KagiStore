//
//  JITScriptRunnerSafetyTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

final class JITScriptRunnerSafetyTests: XCTestCase {
    func testOversizedSourceIsRejectedBeforeRuntimeCreation() {
        let script = JITScript(
            bundleIdentifier: "com.example.test",
            name: "large",
            source: String(repeating: " ", count: JITScriptRunner.maximumSourceBytes + 1))
        XCTAssertThrowsError(try JITScriptRunner.run(script)) { error in
            XCTAssertEqual(error as? JITScriptRunner.ScriptError, .scriptTooLarge)
        }
    }

    func testOversizedAppContextIsRejected() {
        let script = JITScript(
            bundleIdentifier: "com.example.test",
            name: "context",
            source: "kagi.log('ready');")
        let context = Dictionary(
            uniqueKeysWithValues: (0...JITScriptRunner.maximumAppContextEntries).map {
                ("key\($0)", "value")
            })
        XCTAssertThrowsError(try JITScriptRunner.run(script, appContext: context)) { error in
            XCTAssertEqual(error as? JITScriptRunner.ScriptError, .invalidAppContext)
        }
    }

    #if canImport(JavaScriptCore)
        func testLaunchRequestIsValidatedAndAcceptedOnlyOnce() throws {
            let script = JITScript(
                bundleIdentifier: "com.example.test",
                name: "launch",
                source: """
                    kagi.launch(["--fps", "60"], { GL_ES: "3" });
                    """)
            let result = try JITScriptRunner.run(script)
            XCTAssertEqual(result.launchArguments, ["--fps", "60"])
            XCTAssertEqual(result.environment, ["GL_ES": "3"])
        }

        func testDuplicateLaunchRequestsAreRejected() {
            let script = JITScript(
                bundleIdentifier: "com.example.test",
                name: "duplicate",
                source: """
                    kagi.launch([], {});
                    kagi.launch([], {});
                    """)
            XCTAssertThrowsError(try JITScriptRunner.run(script)) { error in
                XCTAssertEqual(error as? JITScriptRunner.ScriptError, .invalidLaunchRequest)
            }
        }

        func testLogOutputIsBounded() {
            let script = JITScript(
                bundleIdentifier: "com.example.test",
                name: "logs",
                source: """
                    for (var i = 0; i < 201; i++) { kagi.log("line-" + i); }
                    """)
            XCTAssertThrowsError(try JITScriptRunner.run(script)) { error in
                XCTAssertEqual(error as? JITScriptRunner.ScriptError, .outputLimitExceeded)
            }
        }
    #endif
}
