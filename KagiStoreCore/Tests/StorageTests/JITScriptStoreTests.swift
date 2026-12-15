// Copyright (c) KagiStore. All rights reserved.

import Foundation
import Storage
import XCTest

final class JITScriptStoreTests: XCTestCase {
    func testValidatedScriptPersistsDigestAndPerAppAssignment() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let data = Data("console.log('jit');\n".utf8)
        let store = try JITScriptStore(directory: folder)
        let record = try await store.importScript(data: data, fileName: "helper.js")
        XCTAssertEqual(record.byteCount, data.count)
        XCTAssertEqual(record.sha256.count, 64)
        try await store.assign(scriptID: record.id, to: "COM.Example.App")
        let assigned = try await store.assignedScript(for: "com.example.app")
        XCTAssertEqual(assigned?.record, record)
        XCTAssertEqual(assigned?.source, String(decoding: data, as: UTF8.self))

        let reloaded = try JITScriptStore(directory: folder)
        let restoredAssignment = try await reloaded.assignedScript(for: "com.example.app")
        XCTAssertEqual(restoredAssignment?.record, record)
        let unassigned = try await reloaded.assignedScript(for: "com.other.app")
        XCTAssertNil(unassigned)
    }

    func testRejectsInvalidScriptsAndDetectsDigestTampering() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = try JITScriptStore(directory: folder)
        do {
            _ = try await store.importScript(data: Data("x".utf8), fileName: "script.txt")
            XCTFail("Expected extension validation to fail")
        } catch let error as JITScriptStore.ScriptError {
            XCTAssertEqual(error, .invalidExtension)
        }
        for invalidName in ["../script.js", "folder/script.js", "folder\\script.js", "..\\script.js"] {
            do {
                _ = try await store.importScript(data: Data("let x = 1;".utf8), fileName: invalidName)
                XCTFail("Expected path traversal filename to fail: \(invalidName)")
            } catch let error as JITScriptStore.ScriptError {
                XCTAssertEqual(error, .invalidFileName)
            }
        }
        for invalidData in [Data([0xFF]), Data("  \n".utf8)] {
            do {
                _ = try await store.importScript(data: invalidData, fileName: "script.js")
                XCTFail("Expected non-empty UTF-8 validation to fail")
            } catch let error as JITScriptStore.ScriptError {
                XCTAssertEqual(error, .emptyOrInvalidUTF8)
            }
        }
        let record = try await store.importScript(data: Data("let x = 1;".utf8), fileName: "script.js")
        try Data("let x = 2;".utf8).write(
            to: folder.appendingPathComponent("\(record.id)-\(record.fileName)"),
            options: .atomic
        )
        try await store.assign(scriptID: record.id, to: "com.example.app")
        do {
            _ = try await store.assignedScript(for: "com.example.app")
            XCTFail("Expected digest mismatch")
        } catch let error as JITScriptStore.ScriptError {
            XCTAssertEqual(error, .digestMismatch)
        }
    }
}
