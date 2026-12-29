//
//  DevicePresenceSection.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
import KagiStoreKit

/// What the device itself says is installed, and why it may say nothing.
///
/// One listing feeds the Library and the installation queue, so this section shows
/// the same snapshot the rest of the app uses. Unknown is a first-class answer:
/// nothing here turns a failed or partial listing into an absent app.
struct DevicePresenceSection: View {
    @EnvironmentObject private var environment: AppEnvironment
    @EnvironmentObject private var libraryStore: LibraryStore

    @State private var isRefreshing = false

    private var snapshot: DevicePresenceSnapshot { libraryStore.devicePresence }

    private struct PresenceRow: Identifiable {
        let entry: LibraryEntry
        let answer: DevicePresenceAnswer
        var id: String { entry.bundleIdentifier }
    }

    private var presenceRows: [PresenceRow] {
        libraryStore.entries
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            .prefix(5)
            .map {
                PresenceRow(
                    entry: $0,
                    answer: libraryStore.presenceAnswer(for: $0.bundleIdentifier))
            }
    }

    var body: some View {
        Section {
            LabeledContent(
                "Last listing",
                value: snapshot.lastSuccessfulAt == nil
                    ? "Never"
                    : Theme.shortDate(snapshot.lastSuccessfulAt))
            if let device = snapshot.deviceUDID {
                LabeledContent("Device", value: device)
            }
            LabeledContent(
                "Completeness",
                value: snapshot.page?.provenance.completeness.detail ?? "No listing")
            LabeledContent("Presence is", value: snapshot.refreshCurrencyLabel())

            Text(libraryStore.deviceListingStatus())
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if let reason = snapshot.lastUnavailability {
                Label(reason.title, systemImage: "questionmark.circle")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(Theme.warning)
                Text(reason.explanation)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(reason.recovery)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else if snapshot.lastSuccessfulAt == nil {
                Text(snapshot.summary)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            // A record from an earlier launch keeps the date, the device and the
            // count, and says plainly that it is history.
            if snapshot.page == nil, let history = snapshot.history {
                Text(history.summary)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("device-presence.history")
            }

            if !presenceRows.isEmpty {
                ForEach(presenceRows) { row in
                    HStack(spacing: 6) {
                        Text(row.entry.name)
                            .font(.caption)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        DevicePresencePill(
                            presence: row.answer.presence,
                            freshness: row.answer.freshness)
                    }
                    Text(row.answer.detail)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Button {
                isRefreshing = true
                Task {
                    await environment.refreshDevicePresence()
                    isRefreshing = false
                }
            } label: {
                if isRefreshing {
                    Label("Checking the device…", systemImage: "arrow.triangle.2.circlepath")
                } else {
                    Label("Check what the device has installed", systemImage: "iphone.gen3")
                }
            }
            .disabled(isRefreshing)

            Text(libraryStore.deviceListingDiagnostics.summary)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } header: {
            Text("Device presence")
        } footer: {
            Text(
                "Present means a complete listing from this device named the app. Absent "
                    + "means a complete listing did not. Unknown means no trustworthy listing "
                    + "was taken — it never means the app is missing, and it never counts as "
                    + "an installation."
            )
            .font(.caption)
        }
    }
}

/// A compact Present / Absent / Unknown label, using the existing status colours.
///
/// A historical answer says so, so a row can never present an old listing as the
/// device's current state.
struct DevicePresencePill: View {
    let presence: AppPresence
    var freshness: DevicePresenceFreshness = .current

    private var text: String {
        guard let qualifier = answerQualifier else { return presence.title }
        return presence.title + " · " + qualifier.lowercased()
    }

    private var answerQualifier: String? {
        freshness == .current ? nil : freshness.label
    }

    var body: some View {
        Label(text, systemImage: symbol)
            .font(.caption2.weight(.medium))
            .foregroundStyle(tone)
            .labelStyle(.titleAndIcon)
            .accessibilityIdentifier(
                "device-presence.\(presence.title.lowercased())"
                    + (freshness == .current ? "" : ".historical"))
    }

    private var symbol: String {
        switch presence {
        case .present: return "checkmark.circle.fill"
        case .absent: return "minus.circle"
        case .unknown: return "questionmark.circle"
        }
    }

    private var tone: Color {
        switch presence {
        case .present: return Theme.success
        case .absent: return .secondary
        case .unknown: return Theme.warning
        }
    }
}
