// Copyright (c) KagiStore. All rights reserved.

import Foundation
import Storage
import SwiftUI
import UIKit

private enum DiagnosticLogFilter: String, CaseIterable, Identifiable {
    case all
    case errors
    case signing
    case installation
    case certificates
    case network
    case system

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: "All"
        case .errors: "Errors & Warnings"
        case .signing: "Signing"
        case .installation: "Install & Tunnel"
        case .certificates: "Certificates & Apple ID"
        case .network: "Network & Feeds"
        case .system: "Database & System"
        }
    }

    func matches(_ event: DiagnosticEvent) -> Bool {
        switch self {
        case .all: true
        case .errors: event.severity >= .warning
        case .signing: event.domain == .library || event.operation.localizedCaseInsensitiveContains("sign")
        case .installation:
            [.files, .games].contains(event.domain)
                || event.operation.localizedCaseInsensitiveContains("install")
                || event.operation.localizedCaseInsensitiveContains("tunnel")
        case .certificates:
            [.certificates, .keychain].contains(event.domain)
                || event.operation.localizedCaseInsensitiveContains("apple-id")
        case .network: [.network, .sources, .discover].contains(event.domain)
        case .system: [.database, .appLifecycle, .settings, .home].contains(event.domain)
        }
    }
}

struct ActivityLogsView: View {
    let logger: DiagnosticLogger
    var initialEventID: UUID?
    let dismiss: () -> Void

    @Environment(\.appReduceMotionEnabled) private var reduceMotion
    @State private var events: [DiagnosticEvent] = []
    @State private var filter = DiagnosticLogFilter.all
    @State private var query = ""
    @State private var showTraceEvents = false
    @State private var expandedIDs = Set<UUID>()
    @State private var exportURL: URL?
    @State private var alertMessage: String?

    private var visibleEvents: [DiagnosticEvent] {
        Array(events.filter { event in
            let matchesTrace = showTraceEvents || event.severity != .trace
            let searchableFields = [
                event.domain.rawValue,
                event.operation,
                event.stage,
                event.humanSummary,
                event.technicalDetail ?? "",
                event.errorCode ?? "",
                event.engineUsed ?? "",
                event.sourceFile,
                event.sourceFunction
            ] + event.state.flatMap { [$0.key, $0.value] }
            let matchesQuery = query.isEmpty
                || searchableFields.contains { $0.localizedCaseInsensitiveContains(query) }
            return matchesTrace && filter.matches(event) && matchesQuery
        }.reversed())
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                List {
                Section {
                    Picker("Event filter", selection: $filter) {
                        ForEach(DiagnosticLogFilter.allCases) { option in
                            Text(option.title).tag(option)
                        }
                    }
                    .pickerStyle(.menu)
                    Toggle("Include verbose trace events", isOn: $showTraceEvents)
                }

                if visibleEvents.isEmpty {
                    ContentUnavailableView(
                        "No matching diagnostics",
                        systemImage: "text.alignleft",
                        description: Text("Operations and sanitized failure details appear here as they occur.")
                    )
                } else {
                    Section {
                        ForEach(visibleEvents) { event in
                            DiagnosticEventRow(
                                event: event,
                                isExpanded: Binding(
                                    get: { expandedIDs.contains(event.id) },
                                    set: { isExpanded in
                                        if isExpanded {
                                            expandedIDs.insert(event.id)
                                        } else {
                                            expandedIDs.remove(event.id)
                                        }
                                    }
                                )
                            )
                            .id(event.id)
                        }
                    } header: { Text("\(visibleEvents.count) Events") }
                }
            }
            .listStyle(.insetGrouped)
            .searchable(text: $query, prompt: "Search activity and diagnostics")
            .navigationTitle("Activity & Diagnostic Logs")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Done", action: dismiss)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("Copy Diagnostics", systemImage: "doc.on.doc", action: copyDiagnostics)
                        Button("Export Sanitized Text", systemImage: "doc.text") {
                            exportDiagnostics(as: .text)
                        }
                        Button("Export Sanitized JSON", systemImage: "curly braces") {
                            exportDiagnostics(as: .json)
                        }
                        if let exportURL {
                            ShareLink(item: exportURL) {
                                Label("Share Export", systemImage: "square.and.arrow.up")
                            }
                        }
                        Divider()
                        Button("Clear Logs", systemImage: "trash", role: .destructive) {
                            Task { await clearLogs() }
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel("Diagnostic log actions")
                }
            }
            .task {
                events = await logger.snapshot(limit: 500)
                if let initialEventID, events.contains(where: { $0.id == initialEventID }) {
                    expandedIDs.insert(initialEventID)
                    await Task.yield()
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                        proxy.scrollTo(initialEventID, anchor: .center)
                    }
                }
                let stream = await logger.stream(replayExisting: true)
                for await event in stream {
                    guard !Task.isCancelled else { break }
                    guard !events.contains(where: { $0.id == event.id }) else { continue }
                    events.append(event)
                    if events.count > 500 { events.removeFirst(events.count - 500) }
                }
            }
            .alert("Diagnostics", isPresented: Binding(
                get: { alertMessage != nil },
                set: { if !$0 { alertMessage = nil } }
            )) {
                Button("OK", role: .cancel) { alertMessage = nil }
            } message: {
                Text(alertMessage ?? "")
            }
            .onChange(of: events.last?.id) { _, eventID in
                guard let eventID else { return }
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                    proxy.scrollTo(eventID, anchor: .top)
                }
            }
            }
        }
        .onDisappear { removeExport() }
    }

    private func copyDiagnostics() {
        UIPasteboard.general.string = events.map(Self.exportLine).joined(separator: "\n")
        alertMessage = "Sanitized diagnostic trace copied."
    }

    private func clearLogs() async {
        await logger.clear()
        events = []
        expandedIDs.removeAll()
        removeExport()
    }

    private func exportDiagnostics(as format: ExportFormat) {
        Task {
            do {
                let content: Data
                switch format {
                case .text:
                    content = Data(events.map(Self.exportLine).joined(separator: "\n").utf8)
                case .json:
                    let records = events.map(Self.sanitizedRecord)
                    content = try JSONSerialization.data(withJSONObject: records, options: [.prettyPrinted, .sortedKeys])
                }
                removeExport()
                let suffix = format == .text ? "txt" : "json"
                let url = FileManager.default.temporaryDirectory
                    .appendingPathComponent("KagiStore-Diagnostics-\(UUID().uuidString.prefix(8)).\(suffix)")
                try content.write(to: url, options: [.atomic, .completeFileProtection])
                exportURL = url
                alertMessage = "Sanitized diagnostic export is ready to share."
            } catch {
                alertMessage = "Could not create the diagnostic export."
            }
        }
    }

    private func removeExport() {
        guard let exportURL else { return }
        try? FileManager.default.removeItem(at: exportURL)
        self.exportURL = nil
    }

    private static func exportLine(_ event: DiagnosticEvent) -> String {
        let detail = event.technicalDetail.map { " · \(redact($0))" } ?? ""
        let code = event.errorCode.map { " · code \(redact($0))" } ?? ""
        return redact("\(event.consoleLine)\(code)\(detail) [\(event.sourceFile):\(event.sourceLine)]")
    }

    private static func sanitizedRecord(_ event: DiagnosticEvent) -> [String: Any] {
        [
            "id": event.id.uuidString,
            "timestamp": ISO8601DateFormatter().string(from: event.timestamp),
            "domain": event.domain.rawValue,
            "operation": redact(event.operation),
            "stage": redact(event.stage),
            "severity": event.severity.rawValue,
            "humanSummary": redact(event.humanSummary),
            "technicalDetail": event.technicalDetail.map(redact) as Any? ?? NSNull(),
            "errorCode": event.errorCode.map(redact) as Any? ?? NSNull(),
            "engineUsed": event.engineUsed.map(redact) as Any? ?? NSNull(),
            "sourceFile": redact(event.sourceFile),
            "sourceFunction": redact(event.sourceFunction),
            "sourceLine": event.sourceLine,
            "state": event.state.reduce(into: [String: String]()) { result, entry in
                result[redact(entry.key)] = redact(entry.value)
            }
        ]
    }

    /// Redacts credential-like query values and device identifiers while retaining error codes/stages.
    private static func redact(_ value: String) -> String {
        var result = value
        let patterns: [(pattern: String, replacement: String)] = [
            (#"(?i)([?&](?:data|password|passphrase|token|access[-_]?token|refresh[-_]?token|authorization|api[-_]?key|secret|anisette|handoff|jit-script)=)[^&\s]+"#, "$1<redacted>"),
            (#"(?i)(\b(?:password|passphrase|apple[-_ ]?id[-_ ]?token|anisette[-_ ]?(?:header|token)|access[-_]?token|refresh[-_]?token|api[-_]?key|secret|authorization)\s*[:=]\s*)(?:bearer\s+)?[^,;\s]+"#, "$1<redacted>"),
            (#"\b[0-9A-Fa-f]{40}\b"#, "<redacted-device-udid>")
        ]
        for item in patterns {
            result = result.replacingOccurrences(of: item.pattern, with: item.replacement, options: .regularExpression)
        }
        return DiagnosticRedactor.sanitize(result)
    }

    private enum ExportFormat: Equatable {
        case text
        case json
    }
}

private struct DiagnosticEventRow: View {
    let event: DiagnosticEvent
    @Binding var isExpanded: Bool

    private var severityColor: Color {
        switch event.severity {
        case .trace: .secondary
        case .info: .blue
        case .warning: .orange
        case .error: .red
        case .critical: .purple
        }
    }

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            VStack(alignment: .leading, spacing: 7) {
                detailLine("Function", value: event.sourceFunction)
                detailLine("Source", value: "\(event.sourceFile):\(event.sourceLine)")
                if let engineUsed = event.engineUsed { detailLine("Engine", value: engineUsed) }
                if let errorCode = event.errorCode { detailLine("Error", value: errorCode) }
                if let technicalDetail = event.technicalDetail {
                    detailLine("Technical", value: technicalDetail)
                }
                ForEach(event.state.keys.sorted(), id: \.self) { key in
                    if let value = event.state[key] { detailLine(key, value: value) }
                }
            }
            .font(.caption.monospaced())
            .textSelection(.enabled)
            .padding(.vertical, 5)
        } label: {
            HStack(alignment: .top, spacing: 9) {
                Circle()
                    .fill(severityColor)
                    .frame(width: 8, height: 8)
                    .padding(.top, 5)
                VStack(alignment: .leading, spacing: 3) {
                    Text(event.humanSummary)
                        .font(.subheadline.weight(.medium))
                    Text("\(event.timestampText) · \(event.domain.rawValue) · \(event.stage)")
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                }
            }
            .accessibilityElement(children: .combine)
        }
    }

    private func detailLine(_ title: String, value: String) -> some View {
        HStack(alignment: .top, spacing: 5) {
            Text("\(title):").foregroundStyle(.secondary)
            Text(value)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
