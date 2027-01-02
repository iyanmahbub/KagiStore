//
//  AppNoteStoreTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest

@testable import KagiStoreKit

final class AppNoteStoreTests: XCTestCase {
    private var fileURL: URL!

    override func setUpWithError() throws {
        fileURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppNoteStoreTests-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("notes.json")
    }

    override func tearDownWithError() throws {
        if let fileURL {
            try? FileManager.default.removeItem(at: fileURL.deletingLastPathComponent())
        }
        fileURL = nil
    }

    func testSavingAndReadingANote() async throws {
        let store = AppNoteStore(fileURL: fileURL)
        let stored = try await store.setNote("  needs the locale tweak  ", for: "com.example.app")
        XCTAssertEqual(stored, "needs the locale tweak")
        let readBack = await store.note(for: "com.example.app")
        XCTAssertEqual(readBack, "needs the locale tweak")
        let unrelated = await store.note(for: "com.example.other")
        XCTAssertEqual(unrelated, "")
    }

    func testAnEmptyNoteIsADeletion() async throws {
        let store = AppNoteStore(fileURL: fileURL)
        _ = try await store.setNote("temporary", for: "com.example.app")
        let cleared = try await store.setNote("   \n ", for: "com.example.app")
        XCTAssertEqual(cleared, "")
        let notes = await store.allNotes()
        XCTAssertTrue(notes.isEmpty)
    }

    func testALongNoteIsClippedToTheLimit() async throws {
        let store = AppNoteStore(fileURL: fileURL)
        let long = String(repeating: "x", count: AppNoteStore.maximumLength + 50)
        let stored = try await store.setNote(long, for: "com.example.app")
        XCTAssertEqual(stored.count, AppNoteStore.maximumLength)
    }

    func testNotesSurviveAFreshStore() async throws {
        let store = AppNoteStore(fileURL: fileURL)
        _ = try await store.setNote("kept", for: "com.example.app")
        let reopened = AppNoteStore(fileURL: fileURL)
        let readBack = await reopened.note(for: "com.example.app")
        XCTAssertEqual(readBack, "kept")
    }

    func testAnEmptyBundleIdentifierIsRefused() async throws {
        let store = AppNoteStore(fileURL: fileURL)
        let stored = try await store.setNote("ignored", for: "")
        XCTAssertEqual(stored, "")
        let notes = await store.allNotes()
        XCTAssertTrue(notes.isEmpty)
    }

    func testPruneDropsNotesForUninstalledApps() async throws {
        let store = AppNoteStore(fileURL: fileURL)
        _ = try await store.setNote("one", for: "com.example.one")
        _ = try await store.setNote("two", for: "com.example.two")
        let removed = try await store.prune(keeping: ["com.example.one"])
        XCTAssertEqual(removed, 1)
        let notes = await store.allNotes()
        XCTAssertEqual(notes.keys.sorted(), ["com.example.one"])
        let again = try await store.prune(keeping: ["com.example.one"])
        XCTAssertEqual(again, 0)
    }

    func testRemoveNoteIsIdempotent() async throws {
        let store = AppNoteStore(fileURL: fileURL)
        _ = try await store.setNote("gone", for: "com.example.app")
        try await store.removeNote(for: "com.example.app")
        let notes = await store.allNotes()
        XCTAssertTrue(notes.isEmpty)
        try await store.removeNote(for: "com.example.app")
    }

    func testTheFileIsWrittenWithSortedKeys() async throws {
        let store = AppNoteStore(fileURL: fileURL)
        _ = try await store.setNote("b", for: "com.example.b")
        _ = try await store.setNote("a", for: "com.example.a")
        let data = try Data(contentsOf: fileURL)
        let text = String(decoding: data, as: UTF8.self)
        guard let firstA = text.range(of: "com.example.a"),
            let firstB = text.range(of: "com.example.b")
        else { return XCTFail("Both notes should be in the file: \(text)") }
        XCTAssertLessThan(firstA.lowerBound, firstB.lowerBound)
    }
}
