//
//  HexFileDocumentTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import XCTest
@testable import KagiStoreKit

final class HexFileDocumentTests: XCTestCase {
    func testReadsOnlyRequestedPageAtOffset() throws {
        let (root, file) = try makeDocument(Data((0..<64).map(UInt8.init)))
        defer { try? FileManager.default.removeItem(at: root) }

        let page = try HexFileDocument.readPage(
            at: file, workspace: root,
            offset: 16, length: 12)

        XCTAssertEqual(page.fileSize, 64)
        XCTAssertEqual(page.offset, 16)
        XCTAssertEqual(Array(page.bytes), Array(16..<28).map(UInt8.init))
    }

    func testReplacesSingleByteWithoutChangingLength() throws {
        let initial = Data("0123456789abcdef".utf8)
        let (root, file) = try makeDocument(initial)
        defer { try? FileManager.default.removeItem(at: root) }
        let page = try HexFileDocument.readPage(at: file, workspace: root)

        try HexFileDocument.replaceByte(
            at: file, workspace: root,
            fileOffset: 5, with: 0xFE,
            expectedPage: page)

        var expected = initial
        expected[5] = 0xFE
        XCTAssertEqual(try Data(contentsOf: file), expected)
        XCTAssertEqual(
            try FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int,
            initial.count)
    }

    func testRejectsStalePageAndOutOfRangeEdit() throws {
        let (root, file) = try makeDocument(Data("old".utf8))
        defer { try? FileManager.default.removeItem(at: root) }
        let page = try HexFileDocument.readPage(at: file, workspace: root)
        try Data("newer".utf8).write(to: file, options: .atomic)

        XCTAssertThrowsError(
            try HexFileDocument.replaceByte(
                at: file, workspace: root, fileOffset: 0, with: 0,
                expectedPage: page)
        ) { error in
            XCTAssertEqual(error as? HexFileDocument.DocumentError, .fileChanged)
        }
    }

    func testRejectsOutsidePathsAndSymbolicLinks() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("HexWorkspace-\(UUID().uuidString)", isDirectory: true)
        let outside = FileManager.default.temporaryDirectory
            .appendingPathComponent("HexOutside-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("private".utf8).write(to: outside)
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: outside)
        }
        let link = root.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)

        XCTAssertThrowsError(try HexFileDocument.readPage(at: outside, workspace: root)) { error in
            XCTAssertEqual(error as? HexFileDocument.DocumentError, .outsideWorkspace)
        }
        XCTAssertThrowsError(try HexFileDocument.readPage(at: link, workspace: root))
    }

    func testRejectsNegativePageOffset() throws {
        let (root, file) = try makeDocument(Data(repeating: 0xAA, count: 32))
        defer { try? FileManager.default.removeItem(at: root) }

        XCTAssertThrowsError(
            try HexFileDocument.readPage(
                at: file, workspace: root, offset: -1)) { error in
            XCTAssertEqual(error as? HexFileDocument.DocumentError, .invalidOffset)
        }
    }

    func testRejectsPageLengthBeyondLimit() throws {
        let (root, file) = try makeDocument(Data(repeating: 0xAA, count: 32))
        defer { try? FileManager.default.removeItem(at: root) }

        XCTAssertThrowsError(
            try HexFileDocument.readPage(
                at: file, workspace: root, length: HexFileDocument.pageSize + 1)) { error in
            XCTAssertEqual(error as? HexFileDocument.DocumentError, .invalidOffset)
        }
    }

    func testRejectsOffsetPastEndOfFile() throws {
        let (root, file) = try makeDocument(Data(repeating: 0xAA, count: 32))
        defer { try? FileManager.default.removeItem(at: root) }

        XCTAssertThrowsError(
            try HexFileDocument.readPage(
                at: file, workspace: root, offset: 33)) { error in
            XCTAssertEqual(error as? HexFileDocument.DocumentError, .invalidOffset)
        }
    }

    func testRejectsMaximumOffsetWithoutOverflow() throws {
        let (root, file) = try makeDocument(Data(repeating: 0xAA, count: 32))
        defer { try? FileManager.default.removeItem(at: root) }

        XCTAssertThrowsError(
            try HexFileDocument.readPage(
                at: file, workspace: root, offset: Int64.max)) { error in
            XCTAssertEqual(error as? HexFileDocument.DocumentError, .invalidOffset)
        }
    }

    func testEditableSizeBoundaryAndMaximumInteger() throws {
        XCTAssertNoThrow(
            try HexFileDocument.validateEditableSize(HexFileDocument.maximumEditableSize))
        XCTAssertThrowsError(
            try HexFileDocument.validateEditableSize(HexFileDocument.maximumEditableSize + 1)
        ) { error in
            XCTAssertEqual(error as? HexFileDocument.DocumentError, .tooLargeToEdit)
        }
        XCTAssertThrowsError(
            try HexFileDocument.validateEditableSize(Int64.max)) { error in
            XCTAssertEqual(error as? HexFileDocument.DocumentError, .tooLargeToEdit)
        }
    }

    private func makeDocument(_ data: Data) throws -> (URL, URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("HexWorkspace-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let file = root.appendingPathComponent("document.bin")
        try data.write(to: file)
        return (root, file)
    }
}
