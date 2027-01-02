//
//  AutomationView.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
import UIKit
import KagiStoreKit

/// Automation controls share the app's durable queue and the authenticated
/// remote inbox. No rule is allowed to sign or install without a user action.
struct AutomationView: View {
    @EnvironmentObject private var environment: AppEnvironment
    @State private var isRefreshing = false
    @State private var isRunningAutomation = false
    @State private var refreshResult: String?
    @State private var username = "kagistore"
    @State private var password = ""
    @State private var isServerRunning = false
    @State private var serverAddress: URL?
    @State private var serverError: String?
    @State private var showingPassword = false
    @State private var viewRevision = 0

    private var rules: [AutomationRule] {
        _ = viewRevision
        return environment.automationCoordinator.store.rules
    }

    private var history: [AutomationRunRecord] {
        _ = viewRevision
        return Array(environment.automationCoordinator.store.history.suffix(8).reversed())
    }

    var body: some View {
        List {
            Section {
                Button {
                    Task { await refreshSources() }
                } label: {
                    Label(
                        isRefreshing ? "Refreshing sources…" : "Refresh sources now",
                        systemImage: "arrow.clockwise")
                }
                .disabled(isRefreshing)

                if isRunningAutomation {
                    Button(role: .destructive) {
                        environment.automationCoordinator.cancelCurrentRun()
                    } label: {
                        Label("Cancel automation", systemImage: "xmark.circle")
                    }
                } else {
                    Button {
                        Task { await runDueAutomations() }
                    } label: {
                        Label("Run due automations", systemImage: "gearshape.2")
                    }
                }

                if let refreshResult {
                    Text(refreshResult)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                LabeledContent("Queue", value: "\(environment.automationCoordinator.store.jobs.count) pending")
                if let error = environment.automationCoordinator.store.persistenceError {
                    Label("Automation state is not writable: \(String(describing: error))", systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(Theme.danger)
                }
            } header: {
                Text("Quick actions")
            }

            Section {
                if rules.isEmpty {
                    ContentUnavailableView(
                        "Automation unavailable",
                        systemImage: "gearshape.2",
                        description: Text("Saved automation rules could not be loaded. The existing state was preserved."))
                } else {
                    ForEach(rules) { rule in
                        Toggle(isOn: Binding(
                            get: { environment.automationCoordinator.store.rules.first(where: { $0.id == rule.id })?.isEnabled ?? false },
                            set: { enabled in
                                do {
                                    try environment.automationCoordinator.setEnabled(enabled, ruleID: rule.id)
                                    viewRevision &+= 1
                                    try? BackgroundRefresh.schedule()
                                } catch {
                                    refreshResult = "The rule could not be saved: \(error.localizedDescription)"
                                }
                            })) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(rule.name)
                                    Text("\(rule.action == .refreshProfiles ? "Profile renewal" : "Source refresh") · every \(Self.intervalLabel(rule.minimumInterval))")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    if let last = rule.lastRunAt {
                                        Text("Last run: \(last.formatted(date: .abbreviated, time: .shortened))")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                    }
                }
            } header: {
                Text("Automation rules")
            } footer: {
                Text("iOS decides when background tasks actually run. Rules never bypass Apple sign-in, provisioning, certificate, device or user-confirmation requirements.")
            }

            Section {
                if history.isEmpty {
                    Text("No automation runs recorded yet.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(history) { item in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(item.ruleName)
                                    .font(.subheadline.weight(.medium))
                                Spacer()
                                Text(Self.outcomeLabel(item.outcome))
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(item.outcome == .succeeded ? Theme.success : Theme.warning)
                            }
                            Text(item.detail)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(3)
                            Text(item.finishedAt.formatted(date: .abbreviated, time: .shortened))
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.vertical, 3)
                    }
                }
            } header: {
                Text("Execution history")
            }

            webDAVSection

            Section {
                AutomationActionRow(
                    title: "Refresh KagiStore Sources",
                    detail: "Refresh enabled sources and rebuild the app catalog.",
                    symbol: "square.stack.3d.up")
                AutomationActionRow(
                    title: "Download KagiStore App",
                    detail: "Find a catalog app by bundle identifier and queue its package.",
                    symbol: "arrow.down.app")
                AutomationActionRow(
                    title: "KagiStore Queue Status",
                    detail: "Report the current download and installation queue.",
                    symbol: "list.bullet.rectangle")
                AutomationActionRow(
                    title: "Sign KagiStore IPA",
                    detail: "Stage a selected IPA for the app's existing signing flow.",
                    symbol: "signature")
            } header: {
                Text("App Intents")
            } footer: {
                Text("These actions are implemented by KagiStore's App Intents target.")
            }

            Section("Live queue") {
                LabeledContent(
                    "Active downloads and installs",
                    value: String(environment.downloadStore.activeCount))
                if environment.downloadStore.hasFailures {
                    Label("One or more queue items failed", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(Theme.warning)
                }
            }
        }
        .navigationTitle("Automation Center")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            username = environment.webDAVUsername
            password = environment.loadWebDAVPassword() ?? ""
            isServerRunning = environment.webDAVServer.isRunning
            serverAddress = environment.webDAVAddress
        }
        .onChange(of: environment.webDAVServer.isRunning) { _, running in
            isServerRunning = running
        }
    }

    private var webDAVSection: some View {
        Section {
            Toggle("Enable WebDAV remote access", isOn: Binding(
                get: { isServerRunning },
                set: { enabled in
                    if enabled {
                        startWebDAV()
                    } else {
                        environment.stopWebDAVServer()
                        isServerRunning = false
                        serverAddress = nil
                    }
                }))
            TextField("Username", text: $username)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            HStack {
                Group {
                    if showingPassword {
                        TextField("Password (16+ characters)", text: $password)
                    } else {
                        SecureField("Password (16+ characters)", text: $password)
                    }
                }
                Button(showingPassword ? "Hide" : "Show") {
                    showingPassword.toggle()
                }
                .font(.caption)
            }
            Button("Generate strong password") {
                password = UUID().uuidString + UUID().uuidString
                showingPassword = false
            }
            .font(.footnote)

            if isServerRunning, let serverAddress {
                LabeledContent("HTTPS address") {
                    Text(serverAddress.absoluteString)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                }
                Button {
                    UIPasteboard.general.string = serverAddress.absoluteString
                    refreshResult = "WebDAV address copied."
                } label: {
                    Label("Copy address", systemImage: "doc.on.doc")
                }
                Text("Port \(LocalWebDAVServer.port) · TLS · Basic authentication")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("Install the KagiStore Local Install CA trust profile on the connecting device first. You can export it from Settings → Installation Methods.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("Uploads are staged in RemoteInbox. They are not automatically signed or installed.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text("The server is off. Choose a unique password of at least 16 characters before enabling remote access.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if let serverError {
                Label(serverError, systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(Theme.danger)
            }

            if !environment.webDAVServer.recentEvents.isEmpty {
                Divider()
                Text("Recent remote activity")
                    .font(.subheadline.weight(.semibold))
                ForEach(environment.webDAVServer.recentEvents.suffix(8).reversed()) { event in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(event.method)  \(event.path)")
                                .font(.caption.monospaced())
                                .lineLimit(1)
                            Text(event.date.formatted(date: .abbreviated, time: .shortened))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(String(event.status))
                            .font(.caption.monospacedDigit())
                    }
                }
            }
        } header: {
            Text("Remote management · WebDAV")
        } footer: {
            Text("The server exposes only the dedicated RemoteInbox directory over HTTPS. Stop it when finished and use it only on a trusted local network. iOS may suspend background network services.")
        }
    }

    @MainActor
    private func startWebDAV() {
        serverError = nil
        do {
            serverAddress = try environment.startWebDAVServer(
                username: username, password: password)
            isServerRunning = true
            refreshResult = "Secure WebDAV server started."
        } catch {
            isServerRunning = false
            serverError = error.localizedDescription
        }
    }

    @MainActor
    private func refreshSources() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        await environment.sourceStore.refreshAll()
        if environment.sourceStore.lastRefreshErrors.isEmpty {
            refreshResult = "Catalog now contains \(environment.sourceStore.catalog.appCount) apps."
        } else {
            refreshResult = "\(environment.sourceStore.lastRefreshErrors.count) source(s) failed. Last accepted catalog was retained."
        }
    }

    @MainActor
    private func runDueAutomations() async {
        guard !isRunningAutomation else { return }
        isRunningAutomation = true
        defer { isRunningAutomation = false }
        _ = await environment.automationCoordinator.run(trigger: .profileExpiry)
        _ = await environment.automationCoordinator.run(trigger: .scheduled)
        viewRevision &+= 1
        refreshResult = environment.automationCoordinator.lastSummary
        try? BackgroundRefresh.schedule()
    }

    private static func intervalLabel(_ seconds: TimeInterval) -> String {
        let hours = Int(seconds / 3_600)
        if hours >= 24 { return "\(hours / 24) day(s)" }
        return "\(max(hours, 1)) hour(s)"
    }

    private static func outcomeLabel(_ outcome: AutomationRunOutcome) -> String {
        switch outcome {
        case .succeeded: "Succeeded"
        case .failed: "Failed"
        case .cancelled: "Cancelled"
        case .skipped: "Skipped"
        case .retryScheduled: "Retry queued"
        }
    }
}

private struct AutomationActionRow: View {
    let title: String
    let detail: String
    let symbol: String

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                Text(detail)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        } icon: {
            Image(systemName: symbol)
                .foregroundStyle(Theme.accent)
        }
        .padding(.vertical, 3)
    }
}
