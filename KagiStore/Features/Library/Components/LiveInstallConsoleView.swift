// Copyright (c) KagiStore. All rights reserved.

import Storage
import SwiftUI
import UIKit

/// Optional live trace drawer shown only while signing or installation work is active.
struct LiveInstallConsoleView: View {
    let logger: DiagnosticLogger

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var events: [DiagnosticEvent] = []
    @State private var isExpanded = true

    private var relevantEvents: [DiagnosticEvent] {
        events.filter {
            [.library, .files, .games, .certificates, .keychain, .network, .database].contains($0.domain)
        }
    }

    var body: some View {
        Section {
            DisclosureGroup(isExpanded: $isExpanded) {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 7) {
                            ForEach(relevantEvents) { event in
                                HStack(alignment: .top, spacing: 8) {
                                    Circle()
                                        .fill(color(for: event.severity))
                                        .frame(width: 7, height: 7)
                                        .padding(.top, 5)
                                    Text(event.consoleLine)
                                        .font(.caption2.monospaced())
                                        .textSelection(.enabled)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .id(event.id)
                                }
                            }
                            if relevantEvents.isEmpty {
                                Text("Waiting for signing and installation stages…")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        .padding(10)
                    }
                    .frame(maxHeight: 220)
                    .onChange(of: relevantEvents.last?.id) { _, eventID in
                        guard let eventID else { return }
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                            proxy.scrollTo(eventID, anchor: .bottom)
                        }
                    }
                }
                HStack {
                    Text("\(relevantEvents.count) recent live events")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Copy Live Trace", systemImage: "doc.on.doc") {
                        UIPasteboard.general.string = relevantEvents
                            .map(\.consoleLine)
                            .joined(separator: "\n")
                    }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.bordered)
                    .disabled(relevantEvents.isEmpty)
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 8)
            } label: {
                Label("Live Install Console", systemImage: "waveform.path")
                    .font(.subheadline.weight(.semibold))
            }
            .padding(.top, 4)
            .crystalSurface(cornerRadius: 16, tint: AppTheme.accent)
            .listRowBackground(Color.clear)
        }
        .task {
            let stream = await logger.stream(replayExisting: false)
            for await event in stream {
                guard !Task.isCancelled else { break }
                events.append(event)
                if events.count > 200 { events.removeFirst(events.count - 200) }
            }
        }
    }

    private func color(for severity: DiagnosticSeverity) -> Color {
        switch severity {
        case .trace: .secondary
        case .info: .blue
        case .warning: .orange
        case .error: .red
        case .critical: .purple
        }
    }
}
