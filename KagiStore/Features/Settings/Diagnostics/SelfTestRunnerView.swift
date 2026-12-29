//
//  SelfTestRunnerView.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI

/// The self-test runner: every check runs in order, and each row fills in as its
/// answer arrives so a slow probe does not hide the ones behind it.
struct SelfTestRunnerView: View {
    @StateObject private var model = SelfTestRunnerModel()

    var body: some View {
        List {
            Section {
                HStack(spacing: 12) {
                    summaryBadge
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.summaryTitle)
                            .font(.subheadline.weight(.semibold))
                        Text(model.summaryDetail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Button {
                    Task { await model.runAll() }
                } label: {
                    Label(
                        model.hasRun ? "Run every check again" : "Run every check",
                        systemImage: "checkmark.seal")
                }
                .disabled(model.isRunning)
                .accessibilityIdentifier("settings.selfTest.run")
            } footer: {
                Text(
                    "Every check compares this build against itself: routes, archives, feeds, signing plans, device framing, the loopback responder, the backup envelope and the Keychain. Nothing leaves the device and no certificate or Apple ID is needed."
                )
            }

            Section {
                ForEach(model.rows) { row in
                    SelfTestRowView(row: row)
                }
            } header: {
                Text("Checks")
            } footer: {
                if let finished = model.finishedAt {
                    Text("Last run \(finished.formatted(date: .omitted, time: .standard)).")
                }
            }
        }
        .navigationTitle("Self-Test")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            if !model.hasRun { await model.runAll() }
        }
    }

    private var summaryBadge: some View {
        ZStack {
            Circle()
                .fill(badgeColor.opacity(0.18))
                .frame(width: 34, height: 34)
            if model.isRunning {
                ProgressView()
            } else {
                Image(systemName: badgeSymbol)
                    .foregroundStyle(badgeColor)
            }
        }
    }

    private var badgeColor: Color {
        if model.isRunning { return .secondary }
        if model.failedCount > 0 { return Theme.danger }
        return model.hasRun ? .green : .secondary
    }

    private var badgeSymbol: String {
        if model.failedCount > 0 { return "xmark" }
        return model.hasRun ? "checkmark" : "stethoscope"
    }
}

/// One row: what was checked, whether it passed, and the evidence.
struct SelfTestRowView: View {
    let row: SelfTestRunnerModel.Row

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            icon
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 3) {
                Text(row.name)
                    .font(.subheadline.weight(.medium))
                if let detail = row.detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(row.didFail ? Theme.danger : .secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            if let seconds = row.duration {
                Text(String(format: "%.0f ms", seconds * 1_000))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, 2)
        .accessibilityIdentifier("settings.selfTest.row.\(row.id)")
    }

    @ViewBuilder
    private var icon: some View {
        switch row.state {
        case .pending:
            Image(systemName: "circle.dotted").foregroundStyle(.tertiary)
        case .running:
            ProgressView().controlSize(.small)
        case .passed:
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .failed:
            Image(systemName: "xmark.octagon.fill").foregroundStyle(Theme.danger)
        }
    }
}

/// Runs the suite and holds the rows.
@MainActor
final class SelfTestRunnerModel: ObservableObject {
    struct Row: Identifiable, Equatable {
        enum State: Equatable { case pending, running, passed, failed }

        let id: String
        let name: String
        var state: State = .pending
        var detail: String?
        var duration: TimeInterval?

        var didFail: Bool { state == .failed }
    }

    @Published private(set) var rows: [Row] = []
    @Published private(set) var isRunning = false
    @Published private(set) var finishedAt: Date?

    private var checks: [SelfTestCheck] = []

    var hasRun: Bool { finishedAt != nil }
    var failedCount: Int { rows.filter { $0.state == .failed }.count }
    var passedCount: Int { rows.filter { $0.state == .passed }.count }

    var summaryTitle: String {
        if isRunning { return "Running…" }
        guard hasRun else { return "Not run yet" }
        return failedCount == 0
            ? "All \(passedCount) checks passed"
            : "\(failedCount) of \(rows.count) checks failed"
    }

    var summaryDetail: String {
        if isRunning {
            return "\(passedCount + failedCount) of \(rows.count) finished."
        }
        guard hasRun else {
            return "Run the suite to check this build's own subsystems."
        }
        return failedCount == 0
            ? "Routes, archives, feeds, signing, transport and storage are intact."
            : "Open a failed row for the evidence it reported."
    }

    func runAll() async {
        guard !isRunning else { return }
        isRunning = true
        finishedAt = nil
        let checks = checks.isEmpty ? SelfTestSuite.checks() : checks
        self.checks = checks
        rows = checks.map { Row(id: $0.id, name: $0.name) }
        for index in rows.indices {
            rows[index].state = .running
            let started = Date()
            do {
                let evidence = try await checks[index].run()
                rows[index].state = .passed
                rows[index].detail = evidence
            } catch {
                rows[index].state = .failed
                rows[index].detail = error.localizedDescription
            }
            rows[index].duration = Date().timeIntervalSince(started)
            // Let the list redraw between checks so a slow one does not look stuck.
            await Task.yield()
        }
        isRunning = false
        finishedAt = Date()
    }
}
