// Copyright (c) KagiStore. All rights reserved.

import Darwin
import Foundation
import OSLog
import Signing
import Storage
import SwiftUI
import UIKit

/// Sequential on-device checks with live results and a copyable, shareable diagnostic report.
struct SelfTestRunnerView: View {
    let container: AppContainer

    @State private var results: [AppSelfTestResult] = []
    @State private var isRunning = false
    @State private var reportCopied = false
    @State private var report = ""
    @State private var selectedFilter: ResultFilter = .all

    private enum ResultFilter: String, CaseIterable, Identifiable {
        case all = "All"
        case failedOnly = "Failed Only"
        case passed = "Passed"
        var id: String { rawValue }
    }

    private var visibleResults: [AppSelfTestResult] {
        switch selectedFilter {
        case .all: results
        case .failedOnly: results.filter { $0.status == .fail }
        case .passed: results.filter { $0.status == .pass }
        }
    }

    var body: some View {
        Section {
            Button {
                Task { await runChecks() }
            } label: {
                Label(isRunning ? "Running Self-Test…" : "Run Self-Test", systemImage: "stethoscope")
            }
            .disabled(isRunning)
            .accessibilityIdentifier("selfTest.run")

            if !results.isEmpty {
                summaryPanel
            }

            ForEach(visibleResults) { result in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(result.status.rawValue)
                            .font(.caption.weight(.bold).monospaced())
                            .foregroundStyle(color(for: result.status))
                        Text(result.name).font(.subheadline.weight(.semibold))
                        Spacer()
                        Text("\(result.elapsedMilliseconds) ms")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Text(result.diagnostic)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .accessibilityIdentifier("selfTest.diagnostic.\(result.name)")
                }
                .padding(.vertical, 3)
            }

            if !results.isEmpty {
                Button {
                    UIPasteboard.general.string = report
                    reportCopied = true
                } label: {
                    Label(
                        reportCopied ? "Full Report Copied" : "Copy Full Diagnostic Report",
                        systemImage: "doc.on.doc"
                    )
                }
                .accessibilityIdentifier("selfTest.copyReport")
                ShareLink(item: report) {
                    Label("Share Full Diagnostic Report", systemImage: "square.and.arrow.up")
                }
                .accessibilityIdentifier("selfTest.shareReport")
            }
        } header: { Text("On-Device Self-Test") }
    }

    private var summaryPanel: some View {
        let passed = results.filter { $0.status == .pass }.count
        let warnings = results.filter { $0.status == .warning }.count
        let failed = results.filter { $0.status == .fail }.count
        let skipped = results.filter { $0.status == .skip }.count
        let totalMilliseconds = results.reduce(0) { $0 + $1.elapsedMilliseconds }
        return VStack(alignment: .leading, spacing: 10) {
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 12) {
                summaryCount("Passed", value: passed, tint: .green)
                summaryCount("Warnings", value: warnings, tint: .orange)
                summaryCount("Failed", value: failed, tint: .red)
                summaryCount("Skipped", value: skipped, tint: .secondary)
            }
            Text("Total duration: \(totalMilliseconds) ms")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            Picker("Diagnostic filter", selection: $selectedFilter) {
                ForEach(ResultFilter.allCases) { filter in
                    Text(filter.rawValue).tag(filter)
                }
            }
            .pickerStyle(.segmented)
        }
        .padding(12)
        .crystalSurface(cornerRadius: 14)
    }

    private func summaryCount(_ title: String, value: Int, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title.uppercased()).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
            Text(String(value)).font(.headline.monospacedDigit()).foregroundStyle(tint)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @MainActor
    private func runChecks() async {
        results = []
        selectedFilter = .all
        reportCopied = false
        isRunning = true
        defer { isRunning = false }
        let isUITesting = ProcessInfo.processInfo.arguments.contains("--uitesting")
        let runner = AppSelfTestRunner(checks: AppSelfTestChecks.make(
            anisetteServerURL: container.configuration.anisetteServerURL,
            signer: container.appleIDSigner,
            vault: container.vault,
            isUITesting: isUITesting
        ))
        for await result in await runner.run() {
            results.append(result)
        }
        report = await makeReport()
    }

    private func makeReport() async -> String {
        let info = Bundle.main.infoDictionary ?? [:]
        let appName = info["CFBundleDisplayName"] as? String ?? "KagiStore"
        let version = info["CFBundleShortVersionString"] as? String ?? "Unknown"
        let build = info["CFBundleVersion"] as? String ?? "Unknown"
        let channel = info["KagiStoreChannel"] as? String ?? info["AppEnvironment"] as? String ?? "Unknown"
        let passed = results.filter { $0.status == .pass }.count
        let warnings = results.filter { $0.status == .warning }.count
        let skipped = results.filter { $0.status == .skip }.count
        let failed = results.filter { $0.status == .fail }.count
        let elapsed = results.reduce(0) { $0 + $1.elapsedMilliseconds }
        let outcomes = results.map { result in
            let detail = DiagnosticRedactor.sanitize(result.diagnostic)
            return "\(result.status.rawValue) · \(DiagnosticRedactor.sanitize(result.name)) · "
                + "\(result.elapsedMilliseconds) ms\n\(detail)"
        }.joined(separator: "\n\n")
        let internalEvents = await container.diagnostics.snapshot(limit: 40)
        let internalLines = internalEvents.map { event in
            let detail = event.technicalDetail.map { " · \(DiagnosticRedactor.sanitize($0))" } ?? ""
            return DiagnosticRedactor.sanitize("\(event.consoleLine)\(detail)")
        }
        let osLines = recentOSLogLines()
        let diagnostics = (internalLines + osLines).suffix(60)
        let logText = diagnostics.isEmpty ? "No recent diagnostic events." : diagnostics.joined(separator: "\n")
        let fullReport = "# \(appName) Self-Test Diagnostic Report\n\n"
            + "- App version: \(version) (build \(build))\n"
            + "- Channel: \(channel)\n"
            + "- iOS: \(UIDevice.current.systemVersion)\n"
            + "- Device model: \(deviceModelIdentifier()) (\(UIDevice.current.model))\n"
            + "- Generated: \(ISO8601DateFormatter().string(from: .now))\n"
            + "- Summary: \(passed) passed, \(warnings) warnings, \(failed) failed, \(skipped) skipped "
            + "· \(elapsed) ms\n\n"
            + "## Sequential Self-Test Outcomes\n\n\(outcomes.isEmpty ? "No self-test has run." : outcomes)\n\n"
            + "## Recent Sanitized Internal / OSLog Entries\n\n\(logText)\n"
        return DiagnosticRedactor.sanitize(fullReport)
    }

    private func recentOSLogLines() -> [String] {
        do {
            let store = try OSLogStore(scope: .currentProcessIdentifier)
            let position = store.position(date: Date.now.addingTimeInterval(-24 * 60 * 60))
            let formatter = ISO8601DateFormatter()
            var lines: [String] = []
            for entry in try store.getEntries(at: position) {
                guard let log = entry as? OSLogEntryLog else { continue }
                let message = DiagnosticRedactor.sanitize(log.composedMessage)
                let line = "[\(formatter.string(from: log.date))] [\(log.category)] \(message)"
                lines.append(DiagnosticRedactor.sanitize(line))
                if lines.count > 30 { lines.removeFirst() }
            }
            return lines
        } catch {
            return ["OSLog unavailable: \(DiagnosticRedactor.sanitize(error.localizedDescription))"]
        }
    }

    private func deviceModelIdentifier() -> String {
        var size = 0
        guard sysctlbyname("hw.machine", nil, &size, nil, 0) == 0, size > 0 else {
            return UIDevice.current.model
        }
        var machine = [CChar](repeating: 0, count: size)
        let status = machine.withUnsafeMutableBufferPointer { buffer in
            sysctlbyname("hw.machine", buffer.baseAddress, &size, nil, 0)
        }
        let machineIdentifier = machine.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }
        return status == 0 ? String(decoding: machineIdentifier, as: UTF8.self) : UIDevice.current.model
    }

    private func color(for status: AppSelfTestResult.Status) -> Color {
        switch status {
        case .pass: .green
        case .warning: .orange
        case .skip: .secondary
        case .fail: .red
        }
    }
}
