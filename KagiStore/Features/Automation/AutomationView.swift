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
    @State private var showingAddRule = false
    @State private var newRuleName = ""
    @State private var newRuleTrigger: AutomationTrigger = .scheduled
    @State private var newRuleAction: AutomationAction = .refreshSources
    @State private var newRuleIntervalHours = 12.0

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
                .disabled(isRefreshing || !environment.isReadyForAutomation)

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
                    .disabled(!environment.isReadyForAutomation)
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
                Button {
                    newRuleName = ""
                    newRuleTrigger = .scheduled
                    newRuleAction = .refreshSources
                    newRuleIntervalHours = 12
                    showingAddRule = true
                } label: {
                    Label("Add automation rule", systemImage: "plus.circle")
                }
                if rules.isEmpty {
                    ContentUnavailableView(
                        "Automation unavailable",
                        systemImage: "gearshape.2",
                        description: Text("Saved automation rules could not be loaded. The existing state was preserved."))
                } else {
                    ForEach(rules) { rule in
                        Toggle(
                            isOn: Binding(
                                get: {
                                    environment.automationCoordinator.store.rules.first(where: { $0.id == rule.id })?.isEnabled ?? false
                                },
                                set: { enabled in
                                    do {
                                        try environment.automationCoordinator.setEnabled(enabled, ruleID: rule.id)
                                        viewRevision &+= 1
                                        try? BackgroundRefresh.schedule()
                                    } catch {
                                        refreshResult = "The rule could not be saved: \(error.localizedDescription)"
                                    }
                                })
                        ) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(rule.name)
                                Text("\(Self.actionLabel(rule.action)) · every \(Self.intervalLabel(rule.minimumInterval))")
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
                Text(
                    "iOS decides when background tasks actually run. Full re-sign and reinstall is off by default and requires a retained matching IPA, a saved paired device and a valid signing identity. Rules never bypass Apple authorization or platform restrictions."
                )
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
                                Text(
                                    item.requiresUserAction == true
                                        ? "Action needed" : Self.outcomeLabel(item.outcome)
                                )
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
        .onReceive(environment.automationCoordinator.$revision) { _ in
            viewRevision &+= 1
        }
        .sheet(isPresented: $showingAddRule) {
            addRuleSheet
        }
    }

    private var webDAVSection: some View {
        Section {
            Toggle(
                "Enable WebDAV remote access",
                isOn: Binding(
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
                Link(destination: serverAddress) {
                    Label("Open remote inbox in browser", systemImage: "safari")
                }
                Button {
                    UIPasteboard.general.string = serverAddress.absoluteString
                    refreshResult = "WebDAV address copied."
                } label: {
                    Label("Copy address", systemImage: "doc.on.doc")
                }
                Button("Restart with current credentials") {
                    environment.stopWebDAVServer()
                    startWebDAV()
                }
                .font(.footnote)
                Text("Port \(LocalWebDAVServer.port) · TLS · Basic authentication")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(
                    "Install the KagiStore Local Install CA trust profile on the connecting device first. You can export it from Settings → Installation Methods."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                Text(
                    "Uploads are staged in RemoteInbox, then IPA/TIPA and ZIP files enter KagiStore's normal validated import flow. Uploads are never silently signed or installed."
                )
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
            if let failure = environment.webDAVServer.failureDescription {
                Label("WebDAV listener: \(failure)", systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(Theme.warning)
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
            Text(
                "The server exposes only the dedicated RemoteInbox directory over HTTPS. Stop it when finished and use it only on a trusted local network. iOS may suspend background network services."
            )
        }
    }

    private var addRuleSheet: some View {
        NavigationStack {
            Form {
                Section("Rule") {
                    TextField("Name", text: $newRuleName)
                    Picker("Trigger", selection: $newRuleTrigger) {
                        Text("When app launches").tag(AutomationTrigger.appLaunch)
                        Text("When app returns to foreground").tag(AutomationTrigger.foreground)
                        Text("Background schedule").tag(AutomationTrigger.scheduled)
                        Text("When sources are due").tag(AutomationTrigger.sourceRefreshDue)
                        Text("When profiles need renewal").tag(AutomationTrigger.profileExpiry)
                    }
                    Picker("Action", selection: $newRuleAction) {
                        Text("Refresh all enabled sources").tag(AutomationAction.refreshSources)
                        Text("Refresh due sources").tag(AutomationAction.refreshDueSources)
                        Text("Renew expiring profiles only").tag(AutomationAction.refreshProfiles)
                        Text("Full re-sign and reinstall").tag(AutomationAction.refreshApps)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Minimum interval")
                        Slider(value: $newRuleIntervalHours, in: 1...168, step: 1)
                        Text("\(Int(newRuleIntervalHours)) hour(s)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Section {
                    Text(
                        "Background execution is best-effort. Profile renewal still requires a valid signing identity, Apple authorization and an authenticated paired device."
                    )
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("New Automation Rule")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { showingAddRule = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        let rule = AutomationRule(
                            name: newRuleName.trimmingCharacters(in: .whitespacesAndNewlines),
                            trigger: newRuleTrigger,
                            action: newRuleAction,
                            minimumInterval: newRuleIntervalHours * 3_600)
                        do {
                            try environment.automationCoordinator.addRule(rule)
                            viewRevision &+= 1
                            showingAddRule = false
                            try? BackgroundRefresh.schedule()
                        } catch {
                            serverError = "The automation rule could not be saved: \(error.localizedDescription)"
                        }
                    }
                    .disabled(newRuleName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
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
        _ = await environment.automationCoordinator.runManual(
            action: .refreshSources, title: "Refresh enabled sources")
        viewRevision &+= 1
        refreshResult = environment.automationCoordinator.lastSummary
    }

    @MainActor
    private func runDueAutomations() async {
        guard !isRunningAutomation else { return }
        isRunningAutomation = true
        defer { isRunningAutomation = false }
        _ = await environment.automationCoordinator.run(trigger: .profileExpiry)
        if environment.sourceStore.hasDueSources(
            policy: environment.settingsStore.refreshPolicy)
        {
            _ = await environment.automationCoordinator.run(trigger: .sourceRefreshDue)
        }
        _ = await environment.automationCoordinator.run(trigger: .scheduled)
        viewRevision &+= 1
        refreshResult = environment.automationCoordinator.lastSummary
        try? BackgroundRefresh.schedule()
    }

    private static func actionLabel(_ action: AutomationAction) -> String {
        switch action {
        case .refreshSources: "Refresh all enabled sources"
        case .refreshDueSources: "Refresh due sources"
        case .refreshProfiles: "Profile-only renewal"
        case .refreshApps: "Full re-sign and reinstall"
        }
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
