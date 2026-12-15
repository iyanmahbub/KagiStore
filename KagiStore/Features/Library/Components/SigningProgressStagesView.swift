// Copyright (c) KagiStore. All rights reserved.

import Foundation
import Storage
import SwiftUI

@MainActor
private enum SigningProgressStatus: Equatable {
    case pending
    case current
    case completed
    case failed

    var symbol: String {
        switch self {
        case .pending: "circle"
        case .current: "arrow.triangle.2.circlepath.circle.fill"
        case .completed: "checkmark.circle.fill"
        case .failed: "xmark.circle.fill"
        }
    }

    var color: Color {
        switch self {
        case .pending: .secondary
        case .current: AppTheme.accent
        case .completed: .green
        case .failed: .red
        }
    }
}

private struct SigningProgressRow: Identifiable {
    let id: String
    let title: String
    let status: SigningProgressStatus
}

/// Shows the active IPA pipeline stages as emitted by the native signing engine.
@MainActor
struct SigningProgressStagesView: View {
    let logger: DiagnosticLogger
    let startedAt: Date
    var onRetry: (() -> Void)?

    @State private var events: [DiagnosticEvent] = []

    var body: some View {
        Section {
            ForEach(rows) { row in
                Label(row.title, systemImage: row.status.symbol)
                    .foregroundStyle(row.status.color)
                    .font(.subheadline.weight(row.status == .current ? .semibold : .regular))
            }
            if rows.contains(where: { $0.status == .failed }), let onRetry {
                Button("Retry Sign & Install", systemImage: "arrow.clockwise", action: onRetry)
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
            }
        } header: {
            Text("Signing & Install")
        }
        .task(id: startedAt) {
            events = []
            let stream = await logger.stream(replayExisting: true)
            for await event in stream {
                guard !Task.isCancelled else { break }
                guard event.timestamp >= startedAt, event.domain == .library,
                      event.operation == "signing" else { continue }
                events.append(event)
            }
        }
    }

    private var rows: [SigningProgressRow] {
        let stages: [(String, [String])] = [
            ("Preparing IPA", ["archive-validation", "pre-flight-validation"]),
            ("Processing Application", ["bundle-patch-and-injection"]),
            ("Signing", ["extension-signing", "code-signature"]),
            ("Completing", ["archive-repack"])
        ]
        return stages.map { stage in
            makeRow(title: stage.0, operations: stage.1)
        }
    }

    private func makeRow(title: String, operations: [String]) -> SigningProgressRow {
        let matching = events.filter { event in
            operations.contains { event.stage.hasPrefix($0 + ".") }
        }
        if let latest = matching.last {
            let status: SigningProgressStatus
            if latest.stage.hasSuffix(".failed") || latest.severity == .error {
                status = .failed
            } else if latest.stage.hasSuffix(".completed") {
                status = .completed
            } else {
                status = .current
            }
            return SigningProgressRow(id: title, title: title, status: status)
        }
        return SigningProgressRow(id: title, title: title, status: .pending)
    }
}
