//
//  DiagnosticLogStore.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import KagiStoreKit
import UIKit

/// The screen's view of `AppDiagnosticLogger`: the same ring, classified and
/// filterable, with the two things a person actually needs from a log — copy it,
/// or share it as a file.
///
/// All work is async and off the body: reading the ring, counting buckets and
/// writing an export file each touch disk or an actor, so none of them may run
/// while a row is being laid out.
@MainActor
final class DiagnosticLogStore: ObservableObject {
    static let shared = DiagnosticLogStore()

    @Published private(set) var records: [DiagnosticRecord] = []
    @Published var filter: DiagnosticCategory = .all
    @Published var searchText = ""
    @Published private(set) var counts: [DiagnosticCategory: Int] = [:]
    @Published private(set) var lastRefreshed: Date?
    @Published private(set) var exportURL: URL?
    @Published private(set) var isWorking = false

    /// The filters in the order the screen shows them: everything first, then
    /// the two that explain a failed action, then the pipelines, then transport.
    static let displayOrder: [DiagnosticCategory] = [
        .all, .errors, .signing, .appleIDPortal, .imports, .network, .installation,
    ]

    var visibleRecords: [DiagnosticRecord] {
        let needle = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return records.filter { record in
            guard record.matches(filter) else { return false }
            guard !needle.isEmpty else { return true }
            return record.message.localizedCaseInsensitiveContains(needle)
                || record.category.localizedCaseInsensitiveContains(needle)
        }
    }

    /// Newest first, which is the order a person reads a log in.
    var newestFirst: [DiagnosticRecord] { Array(visibleRecords.reversed()) }

    /// Pulls new `StoreLog` entries in, then re-reads the ring.
    func refresh() async {
        isWorking = true
        defer { isWorking = false }
        _ = await AppDiagnosticLogger.shared.ingest(StoreLog.shared.snapshot())
        records = await AppDiagnosticLogger.shared.snapshot()
        counts = await AppDiagnosticLogger.shared.counts()
        lastRefreshed = Date()
        exportURL = await writeExportFile()
    }

    /// Records a line the pipeline wants on the diagnostic screen as well as in
    /// the exporters.
    func record(_ level: LogLevel, _ category: String, _ message: String) async {
        await AppDiagnosticLogger.shared.record(level, category, message)
        await refresh()
    }

    /// The whole log, unfiltered by category — an export that silently dropped
    /// lines would be the bug report nobody can reproduce — but redacted, because
    /// the export is meant to be pasted into a thread. Emails are masked and
    /// secrets are replaced before the text leaves this function.
    func fullText() async -> String {
        DiagnosticRedactor.redact(await AppDiagnosticLogger.shared.exportText())
    }

    @discardableResult
    func copyFullLog() async -> String {
        let text = await fullText()
        UIPasteboard.general.string = text
        return text
    }

    func copy(_ record: DiagnosticRecord) {
        UIPasteboard.general.string = DiagnosticRedactor.redact(record.line)
    }

    func clear() async {
        await AppDiagnosticLogger.shared.clear()
        await refresh()
    }

    private func writeExportFile() async -> URL? {
        let text = await fullText()
        let stamp = Date().ISO8601Format()
            .replacingOccurrences(of: ":", with: "-")
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("KagiStore-diagnostics-\(stamp).txt")
        do {
            try Data(text.utf8).write(to: url, options: .atomic)
            return url
        } catch {
            return nil
        }
    }
}
