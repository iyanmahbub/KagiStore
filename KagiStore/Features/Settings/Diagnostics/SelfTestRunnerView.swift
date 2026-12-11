// Copyright (c) KagiStore. All rights reserved.

import Foundation
import Signing
import Storage
import SwiftUI
import UIKit

/// Sequential on-device checks with live results and a copyable diagnostic report.
struct SelfTestRunnerView: View {
    let container: AppContainer

    @AppStorage("anisetteServerMode") private var anisetteServerMode = "default"
    @AppStorage("anisetteServerPresetIndex") private var anisetteServerPresetIndex = 0
    @AppStorage("anisetteCustomServerURL") private var anisetteCustomServerURL = ""
    @AppStorage("anisetteServerSelection") private var anisetteServerSelection = "auto"
    @State private var results: [AppSelfTestResult] = []
    @State private var isRunning = false
    @State private var reportCopied = false

    private var anisetteServerURLs: [URL] {
        if anisetteServerSelection != "auto" {
            if anisetteServerSelection == "custom" {
                return AnisetteServerCatalog.validatedServerURL(anisetteCustomServerURL).map { [$0] } ?? []
            }
            return AnisetteServerCatalog.serverURLs(forSelection: anisetteServerSelection)
        }
        switch anisetteServerMode {
        case "preset":
            let presets = AnisetteServerCatalog.serverURLStrings
            guard presets.indices.contains(anisetteServerPresetIndex) else { return [] }
            return [presets[anisetteServerPresetIndex]].compactMap(AnisetteServerCatalog.validatedServerURL)
        case "custom", "selfHosted":
            return AnisetteServerCatalog.validatedServerURL(anisetteCustomServerURL).map { [$0] } ?? []
        default:
            let configured = AnisetteServerCatalog.serverURLs(
                forSelection: container.configuration.anisetteServerURL?.absoluteString
            )
            return configured.isEmpty ? AnisetteServerCatalog.serverURLs(forSelection: nil) : configured
        }
    }

    private var report: String {
        results.map {
            "\($0.status.rawValue) · \($0.name) · \($0.elapsedMilliseconds) ms\n\($0.diagnostic)"
        }
        .joined(separator: "\n\n")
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

            ForEach(results) { result in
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
                    Label(reportCopied ? "Report Copied" : "Copy Self-Test Report", systemImage: "doc.on.doc")
                }
                .accessibilityIdentifier("selfTest.copyReport")
            }
        }
    }

    @MainActor
    private func runChecks() async {
        results = []
        reportCopied = false
        isRunning = true
        defer { isRunning = false }
        let isUITesting = ProcessInfo.processInfo.arguments.contains("--uitesting")
        let runner = AppSelfTestRunner(checks: AppSelfTestChecks.make(
            anisetteServerURLs: anisetteServerURLs,
            signer: container.appleIDSigner,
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
