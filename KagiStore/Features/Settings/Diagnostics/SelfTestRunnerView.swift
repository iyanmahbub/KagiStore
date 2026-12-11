// Copyright (c) KagiStore. All rights reserved.

import Foundation
import Signing
import Storage
import SwiftUI
import UIKit

/// Sequential on-device checks with live results and a copyable diagnostic report.
struct SelfTestRunnerView: View {
    let container: AppContainer

    @State private var results: [AppSelfTestResult] = []
    @State private var isRunning = false
    @State private var reportCopied = false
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

    private var report: String {
        let passed = results.filter { $0.status == .pass }.count
        let warnings = results.filter { $0.status == .warning }.count
        let failed = results.filter { $0.status == .fail }.count
        let duration = results.reduce(0) { $0 + $1.elapsedMilliseconds }
        let header = "Self-Test Summary · Passed: \(passed) · Warnings: \(warnings) "
            + "· Failed: \(failed) · Total: \(duration) ms"
        let details = results.map {
            "\($0.status.rawValue) · \($0.name) · \($0.elapsedMilliseconds) ms\n\($0.diagnostic)"
        }.joined(separator: "\n\n")
        return header + "\n\n" + details
    }

    var body: some View {
        Section("On-Device Self-Test") {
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
            }
        }
    }

    private var summaryPanel: some View {
        let passed = results.filter { $0.status == .pass }.count
        let warnings = results.filter { $0.status == .warning }.count
        let failed = results.filter { $0.status == .fail }.count
        let totalMilliseconds = results.reduce(0) { $0 + $1.elapsedMilliseconds }
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                summaryCount("Passed", value: passed, tint: .green)
                summaryCount("Warnings", value: warnings, tint: .orange)
                summaryCount("Failed", value: failed, tint: .red)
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
    }

    private func color(for status: AppSelfTestResult.Status) -> Color {
        switch status {
        case .pass: .green
        case .warning: .orange
        case .fail: .red
        }
    }
}
