//
//  DiagnosticLogsView.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import KagiStoreKit
import SwiftUI

/// Everything the app logged, on the device, in one screen: runtime steps,
/// Apple ID and portal answers, imports, and network activity, each with the
/// time it happened and secrets already redacted.
///
/// The screen exists because a failed sign, import or portal call used to end in
/// one sentence in an alert. Here that sentence has its context beside it, and
/// two buttons that get the whole thing off the device: copy, or share as a
/// `.txt` file.
struct DiagnosticLogsView: View {
    /// A host that can route passes this; a host that cannot still gets the
    /// explanation without a button that would do nothing.
    var onFix: ((DiagnosticErrorTranslator.Remedy) -> Void)?

    @ObservedObject private var logs = DiagnosticLogStore.shared
    @Environment(\.dismiss) private var dismiss

    @State private var copiedAt: Date?
    @State private var showingClearConfirmation = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                header
                Divider()
                if logs.newestFirst.isEmpty {
                    emptyState
                } else {
                    logList
                }
            }
            .background(Theme.cardBackground)
            .navigationTitle("Diagnostic Logs")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                        .accessibilityIdentifier("diagnostics.close")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showingClearConfirmation = true
                    } label: {
                        Image(systemName: "trash")
                    }
                    .accessibilityLabel("Clear diagnostic log")
                    .accessibilityIdentifier("diagnostics.clear")
                }
            }
            .confirmationDialog(
                "Clear the diagnostic log?",
                isPresented: $showingClearConfirmation,
                titleVisibility: .visible
            ) {
                Button("Clear Log", role: .destructive) {
                    Task { await logs.clear() }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Exported copies already on this device are not affected.")
            }
            .task {
                await logs.refresh()
            }
        }
    }

    // MARK: - Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            categoryFilters
            HStack(spacing: 10) {
                copyButton
                shareButton
            }
            if let refreshed = logs.lastRefreshed {
                Text("\(logs.records.count) line(s) kept — read \(Theme.shortDate(refreshed))")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.ultraThinMaterial)
    }

    private var categoryFilters: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(DiagnosticLogStore.displayOrder) { category in
                    Button {
                        logs.filter = category
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: category.systemImage)
                                .font(.system(size: 11, weight: .semibold))
                            Text(category.title)
                                .font(.caption.weight(.semibold))
                            Text(String(logs.counts[category] ?? 0))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(
                                    logs.filter == category ? Theme.accent : .secondary)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(
                            logs.filter == category ? Theme.accentSoft : Theme.card,
                            in: Capsule()
                        )
                        .foregroundStyle(logs.filter == category ? Theme.accent : .primary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("diagnostics.filter.\(category.rawValue)")
                }
            }
        }
        .accessibilityIdentifier("diagnostics.filters")
    }

    private var copyButton: some View {
        Button {
            Task {
                await logs.copyFullLog()
                copiedAt = Date()
            }
        } label: {
            Label(
                copiedAt == nil ? "Copy Full Log" : "Copied",
                systemImage: copiedAt == nil ? "doc.on.doc" : "checkmark"
            )
            .font(.subheadline.weight(.semibold))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .background(Theme.accent, in: RoundedRectangle(cornerRadius: Theme.Radius.control))
            .foregroundStyle(.white)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("diagnostics.copyAll")
    }

    @ViewBuilder
    private var shareButton: some View {
        if let exportURL = logs.exportURL {
            ShareLink(item: exportURL) {
                Label("Share Log (.txt)", systemImage: "square.and.arrow.up")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.Radius.control))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("diagnostics.share")
        } else {
            Button {
            } label: {
                Label("Share Log (.txt)", systemImage: "square.and.arrow.up")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.Radius.control))
            }
            .buttonStyle(.plain)
            .disabled(true)
            .opacity(0.5)
            .accessibilityIdentifier("diagnostics.share")
        }
    }

    // MARK: - Content

    /// The distinct recognised failures in what is on screen, newest first.
    private var remedies: [DiagnosticErrorTranslator.RemedyMatch] {
        DiagnosticErrorTranslator.remedies(
            in: logs.newestFirst.prefix(300).map(\.message))
    }

    private var logList: some View {
        List {
            DiagnosticRemediesSection(remedies: remedies, onFix: onFix)
            Section {
                SearchBarView(text: $logs.searchText, placeholder: "Filter this category")
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
            }
            Section {
                ForEach(logs.newestFirst) { record in
                    DiagnosticLogRow(record: record) { logs.copy(record) }
                        .listRowBackground(Color.clear)
                }
            } footer: {
                Text("Tap any line to copy it. Secrets are redacted before a line is stored.")
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "text.alignleft")
                .font(.system(size: 30, weight: .light))
                .foregroundStyle(.secondary)
            Text("Nothing logged yet")
                .font(.headline)
            Text("Sign in, import a package, or run a sign and the steps appear here.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityIdentifier("diagnostics.empty")
    }
}

/// One line: when it happened, which subsystem said it, and what it said.
private struct DiagnosticLogRow: View {
    let record: DiagnosticRecord
    let onCopy: () -> Void

    private var levelColor: Color {
        switch record.level {
        case .debug: .secondary
        case .info: Theme.accent
        case .notice: Theme.warning
        case .error: Theme.danger
        }
    }

    var body: some View {
        Button(action: onCopy) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(record.date, format: .dateTime.hour().minute().second())
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Text(record.level.label)
                        .font(.system(size: 9, weight: .bold))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(levelColor.opacity(0.15), in: Capsule())
                        .foregroundStyle(levelColor)
                    Text(record.category)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                Text(record.message)
                    .font(.caption)
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("diagnostics.row")
    }
}
