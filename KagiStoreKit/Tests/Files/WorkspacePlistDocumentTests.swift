//
//  WorkspacePlistDocumentTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import XCTest
@testable import KagiStoreKit

final class WorkspacePlistDocumentTests: XCTestCase {
    func testParsesAndEditsTypedNestedDictionaryAndArrayLeaves() throws {
        let original = try PropertyListSerialization.data(
            fromPropertyList: [
                "Nested": [
                    "items": [NSNumber(value: false), "before"],
                    "count": NSNumber(value: Int64(-9)),
                    "ratio": NSNumber(value: 1.25),
                ],
                "binary": Data([0x00, 0x7F, 0xFF]),
                "date": Date(timeIntervalSince1970: 1_700_000_000),
            ],
            format: .xml,
            options: 0)
        var document = try WorkspacePlistDocument(data: original)

        XCTAssertEqual(
            try document.value(at: [.key("Nested"), .key("items"), .index(0)]),
            .boolean(false))
        XCTAssertEqual(
            try document.value(at: [.key("Nested"), .key("count")]),
            .integer(-9))
        XCTAssertEqual(
            try document.value(at: [.key("binary")]),
            .data(Data([0x00, 0x7F, 0xFF])))

        document = try document.replacingLeaf(
            at: [.key("Nested"), .key("items"), .index(1)],
            with: .string("after"))
        document = try document.replacingLeaf(
            at: [.key("Nested"), .key("count")],
            with: .integer(42))

        let decoded = try XCTUnwrap(
            PropertyListSerialization.propertyList(
                from: document.propertyListData, options: [], format: nil)
                as? [String: Any])
        let nested = try XCTUnwrap(decoded["Nested"] as? [String: Any])
        let items = try XCTUnwrap(nested["items"] as? [Any])
        XCTAssertEqual(items[0] as? Bool, false)
        XCTAssertEqual(items[1] as? String, "after")
        XCTAssertEqual(nested["count"] as? Int, 42)
        XCTAssertEqual(decoded["binary"] as? Data, Data([0x00, 0x7F, 0xFF]))
    }

    func testRejectsMissingPathsAndContainerReplacement() throws {
        let data = try PropertyListSerialization.data(
            fromPropertyList: ["items": ["one"]], format: .xml, options: 0)
        let document = try WorkspacePlistDocument(data: data)

        XCTAssertThrowsError(try document.value(at: [.key("missing")])) { error in
            XCTAssertEqual(error as? WorkspacePlistDocument.DocumentError, .invalidPath)
        }
        XCTAssertThrowsError(
            try document.replacingLeaf(at: [.key("items")], with: .array([]))) { error in
                XCTAssertEqual(
                    error as? WorkspacePlistDocument.DocumentError,
                    .containerEditNotAllowed)
            }
        XCTAssertThrowsError(
            try document.replacingLeaf(at: [.key("items"), .index(2)], with: .string("x"))) { error in
                XCTAssertEqual(error as? WorkspacePlistDocument.DocumentError, .invalidPath)
            }
    }

    func testStructuredEditsPreserveBinaryAndXMLPlistFormats() throws {
        for format in [PropertyListSerialization.PropertyListFormat.xml, .binary] {
            let source = try PropertyListSerialization.data(
                fromPropertyList: ["CFBundleName": "Before", "UIDeviceFamily": [1, 2]],
                format: format, options: 0)
            let document = try WorkspacePlistDocument(data: source)
            let edited = try document.replacingLeaf(
                at: [.key("CFBundleName")], with: .string("After"))
            var actualFormat = PropertyListSerialization.PropertyListFormat.xml
            let decoded = try PropertyListSerialization.propertyList(
                from: edited.propertyListData, options: [], format: &actualFormat)
            XCTAssertEqual(actualFormat, format)
            XCTAssertEqual((decoded as? [String: Any])?["CFBundleName"] as? String, "After")
        }
    }

    func testRequiresBoundedValidDictionaryRoot() throws {
        XCTAssertThrowsError(try WorkspacePlistDocument(data: Data("not plist".utf8))) { error in
            XCTAssertEqual(error as? WorkspacePlistDocument.DocumentError, .invalidPropertyList)
        }
        let array = try PropertyListSerialization.data(
            fromPropertyList: ["root", "array"], format: .xml, options: 0)
        XCTAssertThrowsError(try WorkspacePlistDocument(data: array)) { error in
            XCTAssertEqual(error as? WorkspacePlistDocument.DocumentError, .rootIsNotDictionary)
        }
        XCTAssertThrowsError(try WorkspacePlistDocument(
            data: Data(repeating: 0, count: WorkspacePlistDocument.maximumEditableBytes + 1))) { error in
                XCTAssertEqual(error as? WorkspacePlistDocument.DocumentError, .tooLarge)
            }
    }

    func testAtomicSaveRejectsStaleOutsideAndSymbolicLinkFiles() throws {
        let workspace = FileManager.default.temporaryDirectory
            .appendingPathComponent("WorkspacePlist-\(UUID().uuidString)", isDirectory: true)
        let outside = FileManager.default.temporaryDirectory
            .appendingPathComponent("WorkspacePlistOutside-\(UUID().uuidString).plist")
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        let file = workspace.appendingPathComponent("Info.plist")
        let original = try PropertyListSerialization.data(
            fromPropertyList: ["CFBundleName": "Before"], format: .xml, options: 0)
        try original.write(to: file)
        defer {
            try? FileManager.default.removeItem(at: workspace)
            try? FileManager.default.removeItem(at: outside)
        }

        let document = try WorkspacePlistDocument.load(at: file, workspace: workspace)
        let edited = try document.replacingLeaf(
            at: [.key("CFBundleName")], with: .string("After"))
        try edited.write(to: file, workspace: workspace)
        let saved = try XCTUnwrap(
            PropertyListSerialization.propertyList(
                from: Data(contentsOf: file), options: [], format: nil) as? [String: Any])
        XCTAssertEqual(saved["CFBundleName"] as? String, "After")

        try Data("newer".utf8).write(to: file, options: .atomic)
        XCTAssertThrowsError(try edited.write(to: file, workspace: workspace)) { error in
            XCTAssertEqual(error as? WorkspacePlistDocument.DocumentError, .fileChanged)
        }
        XCTAssertEqual(try Data(contentsOf: file), Data("newer".utf8))

        try original.write(to: outside)
        XCTAssertThrowsError(try WorkspacePlistDocument.load(at: outside, workspace: workspace)) { error in
            XCTAssertEqual(error as? WorkspacePlistDocument.DocumentError, .outsideWorkspace)
        }
        let link = workspace.appendingPathComponent("linked.plist")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
        XCTAssertThrowsError(try WorkspacePlistDocument.load(at: link, workspace: workspace))
    }
}
