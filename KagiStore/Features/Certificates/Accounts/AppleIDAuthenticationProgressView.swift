// Copyright (c) KagiStore. All rights reserved.

import Storage
import SwiftUI

private enum AuthenticationProgressStatus {
    case pending
    case current
    case completed
    case failed
    case notRequired

    var symbol: String {
        switch self {
        case .pending: "circle"
        case .current: "arrow.triangle.2.circlepath.circle.fill"
        case .completed: "checkmark.circle.fill"
        case .failed: "xmark.circle.fill"
        case .notRequired: "minus.circle"
        }
    }

    var color: Color {
        switch self {
        case .pending, .notRequired: .secondary
        case .current: AppTheme.accent
        case .completed: .green
        case .failed: .red
        }
    }
}

private struct AuthenticationProgressStep: Identifiable {
    let title: String
    let operation: String
    let detail: String

    var id: String { operation }
}

private struct AuthenticationProgressRow: Identifiable {
    let id: String
    let title: String
    let status: AuthenticationProgressStatus
    let detail: String
}

/// Displays progress from the actual Apple ID service diagnostics, not guessed time fractions.
struct AppleIDAuthenticationProgressView: View {
    let logger: DiagnosticLogger
    let startedAt: Date

    @State private var events: [DiagnosticEvent] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(rows) { row in
                HStack(alignment: .top, spacing: 9) {
                    Image(systemName: row.status.symbol)
                        .foregroundStyle(row.status.color)
                        .frame(width: 18)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(row.title).font(.subheadline.weight(.medium))
                        Text(row.detail).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding(.vertical, 4)
        .task(id: startedAt) {
            events = []
            let stream = await logger.stream(replayExisting: true)
            for await event in stream {
                guard !Task.isCancelled else { break }
                guard event.timestamp >= startedAt, event.domain == .certificates else { continue }
                events.append(event)
            }
        }
    }

    private var rows: [AuthenticationProgressRow] {
        let mappings = [
            AuthenticationProgressStep(
                title: "Anisette headers",
                operation: "anisette-headers",
                detail: "Machine-authentication headers"
            ),
            AuthenticationProgressStep(
                title: "SRP authentication",
                operation: "grand-slam-srp",
                detail: "Apple GrandSlam sign-in"
            ),
            AuthenticationProgressStep(
                title: "Two-factor verification",
                operation: "apple-id-two-factor",
                detail: "Trusted device or SMS verification"
            ),
            AuthenticationProgressStep(
                title: "Xcode token exchange",
                operation: "xcode-token-exchange",
                detail: "Developer authentication token"
            ),
            AuthenticationProgressStep(
                title: "Device registration",
                operation: "device-registration",
                detail: "Apple developer device"
            ),
            AuthenticationProgressStep(
                title: "Certificate provisioning",
                operation: "credential-provisioning",
                detail: "Development certificate and signing identity"
            )
        ]
        return mappings.map { step in
            makeRow(title: step.title, operation: step.operation, detail: step.detail)
        }
    }

    private var activeOperation: String? {
        events.reduce(nil as String?) { active, event in
            return switch event.stage {
            case "started", "request-started": event.operation
            case "completed", "verified", "created-or-reused", "request-failed":
                active == event.operation ? nil : active
            default:
                event.severity == .error ? event.operation : active
            }
        }
    }

    private func makeRow(title: String, operation: String, detail: String) -> AuthenticationProgressRow {
        let provisioningFailed = events.contains {
            $0.operation == "apple-id-provisioning" && $0.stage == "failed"
        }
        if provisioningFailed, activeOperation == operation {
            return AuthenticationProgressRow(id: operation, title: title, status: .failed, detail: "Failed")
        }
        let matching = events.filter { $0.operation == operation }
        if let latest = matching.last {
            if latest.severity == .error || latest.stage.hasSuffix("failed") {
                return AuthenticationProgressRow(id: operation, title: title, status: .failed, detail: "Failed")
            }
            if latest.stage == "completed" || latest.stage == "verified" || latest.stage == "created-or-reused" {
                return AuthenticationProgressRow(id: operation, title: title, status: .completed, detail: detail)
            }
            return AuthenticationProgressRow(id: operation, title: title, status: .current, detail: detail)
        }
        if operation == "apple-id-two-factor", events.contains(where: { $0.operation == "xcode-token-exchange" }) {
            return AuthenticationProgressRow(
                id: operation,
                title: title,
                status: .notRequired,
                detail: "Not required for this sign-in"
            )
        }
        let hasLaterStarted = events.contains { event in
            event.operation == "xcode-token-exchange" || event.operation == "device-registration"
                || event.operation == "credential-provisioning"
        }
        let status: AuthenticationProgressStatus = hasLaterStarted ? .completed : .pending
        return AuthenticationProgressRow(id: operation, title: title, status: status, detail: detail)
    }
}
