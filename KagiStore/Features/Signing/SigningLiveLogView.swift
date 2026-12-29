//
//  SigningLiveLogView.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
import KagiStoreKit

/// The signing pipeline's own words, while it runs and after it stops.
///
/// `SigningStore.pipelineDiagnostics` was written and never read: the backend
/// recorded what every stage said, and a failed run showed one sentence and a
/// remedy. This is the missing surface — collapsed by default so it does not
/// compete with the form, filterable because a sixty-line run is three lines of
/// trouble and fifty-seven of progress.
struct SigningLiveLogView: View {
    @EnvironmentObject private var signingStore: SigningStore

    enum Filter: String, CaseIterable, Identifiable {
        case all = "All"
        case issues = "Issues"
        case performance = "Performance"
        case install = "Install"

        var id: String { rawValue }

        /// A line belongs to the most specific filter that claims it, so Issues
        /// never hides the failure that also mentions installing.
        func matches(_ line: String) -> Bool {
            let lowered = line.lowercased()
            switch self {
            case .all:
                return true
            case .issues:
                return Self.issueWords.contains { lowered.contains($0) }
            case .performance:
                guard !Self.issueWords.contains(where: { lowered.contains($0) }) else {
                    return false
                }
                return Self.performanceWords.contains { lowered.contains($0) }
            case .install:
                guard !Self.issueWords.contains(where: { lowered.contains($0) })
                else { return false }
                return Self.installWords.contains { lowered.contains($0) }
            }
        }

        private static let issueWords = [
            "error", "failed", "failure", "denied", "refused", "invalid", "cannot",
            "unable", "missing", "revoked", "expired",
        ]
        private static let performanceWords = [
            "elapsed", "ms", "seconds", "duration", "compress", "byte", "took",
        ]
        private static let installWords = [
            "install", "device", "udid", "manifest", "serving", "loopback",
        ]
    }

    @State private var filter: Filter = .all
    @State private var isExpanded = false

    private var lines: [String] {
        signingStore.pipelineDiagnostics.filter { filter.matches($0) }
    }

    var body: some View {
        Section {
            DisclosureGroup(isExpanded: $isExpanded) {
                if signingStore.pipelineDiagnostics.isEmpty {
                    Text("Nothing yet. The log fills in as a signing run works.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    filterChips
                    ScrollView {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(Array(lines.enumerated()), id: \.offset) { item in
                                Text(item.element)
                                    .font(.caption2.monospaced())
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .textSelection(.enabled)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                    .frame(maxHeight: 220)
                    if lines.isEmpty {
                        Text("No line matches this filter.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                if !signingStore.pipelineDiagnostics.isEmpty {
                    Button("Clear log", role: .destructive) {
                        signingStore.clearPipelineDiagnostics()
                    }
                    .font(.caption)
                }
            } label: {
                HStack(spacing: 8) {
                    Label("Live Log", systemImage: "text.alignleft")
                    Spacer(minLength: 8)
                    if !signingStore.pipelineDiagnostics.isEmpty {
                        Text("\(signingStore.pipelineDiagnostics.count)")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .accessibilityIdentifier("signing.liveLog")
        }
    }

    private var filterChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Filter.allCases) { candidate in
                    Button {
                        filter = candidate
                    } label: {
                        Text(LocalizedStringKey(candidate.rawValue))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(filter == candidate ? Theme.accent : .secondary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(
                                filter == candidate ? Theme.accentSoft : Color.clear,
                                in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(filter == candidate ? .isSelected : [])
                    .accessibilityIdentifier("signing.liveLog.\(candidate.rawValue.lowercased())")
                }
            }
            .padding(.vertical, 2)
        }
    }
}
