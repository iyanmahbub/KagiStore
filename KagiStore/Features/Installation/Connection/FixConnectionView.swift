//
//  FixConnectionView.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
import KagiStoreKit
#if canImport(UIKit)
    import UIKit
#endif

/// "Fix My Connection": one button that runs every check and one button per
/// failure that fixes it.
///
/// The screen is deliberately sequential. Each row keeps its own verdict, its own
/// explanation and at most one action, so a person who reads only the first red
/// row still knows what to do. The run never stops at the first failure: a stopped
/// local responder and an unavailable Anisette server are different problems, and hiding the second because
/// the first is louder wastes the trip.
struct FixConnectionView: View {
    @EnvironmentObject private var environment: AppEnvironment
    @EnvironmentObject private var settingsStore: SettingsStore
    @EnvironmentObject private var pairingStore: PairingStore
    @Environment(\.dismiss) private var dismiss

    @ObservedObject private var loopback = LoopbackResponderModel.shared
    @StateObject private var healer = ConnectionHealerModel()
    @State private var showingPairingImporter = false
    @State private var showingAnisetteSheet = false
    @State private var anisetteServerURLString = ""

    var body: some View {
        NavigationStack {
            List {
                Section {
                    checklistRows
                } header: {
                    Text("Checks")
                } footer: {
                    if healer.lastRunFinished {
                        Text(healer.checklist.summary)
                    } else {
                        Text(
                            "Run the check to see what is wrong. It measures network-path availability, stored pairing-record state, the local UDP responder self-test and the Anisette endpoint. It does not establish a remote device session."
                        )
                    }
                }

                if !healer.latencies.isEmpty {
                    Section {
                        ForEach(healer.latencies, id: \.serverURL) { measurement in
                            LabeledContent(
                                measurement.serverURL.host ?? measurement.serverURL.absoluteString,
                                value: AnisetteLatencyRanking.describing(measurement)
                            )
                            .foregroundStyle(measurement.isHealthy ? .primary : .secondary)
                        }
                    } header: {
                        Text("Anisette servers")
                    } footer: {
                        Text(
                            "Round-trip latency, measured now. The fastest healthy server is used automatically."
                        )
                    }
                }

                Section {
                    Button {
                        Task { await runChecks() }
                    } label: {
                        HStack {
                            if healer.isRunning {
                                ProgressView().controlSize(.small)
                            }
                            Text(healer.isRunning ? "Checking…" : "Fix My Connection")
                        }
                    }
                    .disabled(healer.isRunning)
                    .accessibilityIdentifier("connection.fixMyConnection.run")
                }
            }
            .navigationTitle("Fix My Connection")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .fileImporter(
                isPresented: $showingPairingImporter,
                allowedContentTypes: [.data]
            ) { result in
                guard case .success(let url) = result else { return }
                pairingStore.importFrom(url)
                Task { await runChecks() }
            }
            .sheet(isPresented: $showingAnisetteSheet) {
                AnisetteServerSheet(serverURLString: $anisetteServerURLString)
                    .kagiEnvironment()
            }
            .task {
                anisetteServerURLString = settingsStore.anisetteServerURL?.absoluteString ?? ""
                await loopback.refresh()
                healer.configure(
                    pairingStore: pairingStore,
                    settingsStore: settingsStore,
                    loopback: loopback,
                    environment: environment)
                await healer.run()
            }
        }
    }

    @ViewBuilder
    private var checklistRows: some View {
        let checks = healer.checklist.checks
        ForEach(checks) { check in
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 10) {
                    badge(for: check.verdict)
                    Text(title(for: check.kind))
                        .font(.subheadline.weight(.medium))
                    Spacer()
                }
                if !check.detail.isEmpty {
                    Text(check.detail)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let remedy = check.remedy {
                    Button {
                        perform(remedy: remedy, for: check.kind)
                    } label: {
                        Label(remedy, systemImage: icon(for: check.kind))
                            .font(.footnote.weight(.semibold))
                    }
                    .buttonStyle(.borderless)
                }
            }
            .padding(.vertical, 2)
        }
    }

    @ViewBuilder
    private func badge(for verdict: ConnectionCheck.Verdict) -> some View {
        switch verdict {
        case .waiting:
            Image(systemName: "circle.dotted").foregroundStyle(.secondary)
        case .running:
            ProgressView().controlSize(.small)
        case .passed:
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .warning:
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        case .failed:
            Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
        }
    }

    private func title(for kind: ConnectionCheck.Kind) -> String {
        switch kind {
        case .network: return "Network"
        case .pairing: return "Pairing record"
        case .tunnel: return "Local UDP responder"
        case .anisette: return "Anisette server"
        }
    }

    private func icon(for kind: ConnectionCheck.Kind) -> String {
        switch kind {
        case .network: return "wifi"
        case .pairing: return "doc.badge.plus"
        case .tunnel: return "arrow.triangle.2.circlepath"
        case .anisette: return "server.rack"
        }
    }

    /// One tap per failure. Each of these does the real thing: it starts the
    /// responder, opens the pairing importer, or opens the server picker, and
    /// then re-runs the checks. Warnings remain warnings when a live device
    /// transport is not available; a local listener cannot turn them green.
    private func perform(remedy: String, for kind: ConnectionCheck.Kind) {
        switch kind {
        case .network:
            if let url = URL(string: UIApplication.openSettingsURLString) {
                UIApplication.shared.open(url)
            }
        case .pairing:
            showingPairingImporter = true
        case .tunnel:
            Task {
                await loopback.setEnabled(true)
                await runChecks()
            }
        case .anisette:
            showingAnisetteSheet = true
        }
    }

    private func runChecks() async {
        await healer.run()
    }
}

/// The row that opens the wizard, used by Settings and the installation hub so
/// the two entry points cannot drift apart.
struct FixConnectionEntryRow: View {
    @State private var showingWizard = false

    var body: some View {
        Button {
            showingWizard = true
        } label: {
            Label("Fix My Connection", systemImage: "stethoscope")
        }
        .accessibilityIdentifier("connection.fixMyConnection.entry")
        .sheet(isPresented: $showingWizard) {
            FixConnectionView()
                .kagiEnvironment()
        }
    }
}
