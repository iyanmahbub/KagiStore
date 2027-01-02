//
//  AccountsView.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
import KagiStoreKit

/// Accounts destination: every signed-in Apple ID session, team choice,
/// usage lines the relay reports, and the entry points for adding another
/// account or retuning the anisette server.
struct AccountsView: View {
    @EnvironmentObject private var signingStore: SigningStore
    @EnvironmentObject private var settingsStore: SettingsStore

    @State private var showingSignIn = false
    @State private var nativeReauthenticationEmail: String?
    @State private var nativeTeamDrafts: [String: String] = [:]
    @State private var verifyingNativeTeamFor: String?
    @State private var refreshingNativeTeamsFor: String?
    @State private var refreshingNativeSessionFor: String?
    @State private var nativeDeviceUDIDDrafts: [String: String] = [:]
    @State private var nativeDeviceNameDrafts: [String: String] = [:]
    @State private var registeringNativeDeviceFor: String?
    @State private var showingAnisetteSheet = false
    @State private var showingNativeRemovalConfirmation = false
    @State private var nativeSessionPendingRemoval: AppleIDNativeSession?

    var body: some View {
        NavigationStack {
            ZStack {
                screenBackground()
                content
            }
            .confirmationDialog(
                "Remove this Apple Account from this device?",
                isPresented: $showingNativeRemovalConfirmation,
                titleVisibility: .visible
            ) {
                Button("Remove from this device", role: .destructive) {
                    if let session = nativeSessionPendingRemoval {
                        Task { await signingStore.removeNativeAppleSessionLocally(session) }
                    }
                    nativeSessionPendingRemoval = nil
                }
                Button("Cancel", role: .cancel) { nativeSessionPendingRemoval = nil }
            } message: {
                Text("This removes the saved Apple session from this device only. It does not revoke certificates or contact Apple.")
            }
            .navigationTitle("Accounts")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("Sign in with Apple ID", systemImage: "person.badge.key") {
                            nativeReauthenticationEmail = nil
                            showingSignIn = true
                        }
                        Button("Anisette server", systemImage: "server.rack") {
                            showingAnisetteSheet = true
                        }
                    } label: {
                        Label("Add", systemImage: "plus")
                    }
                }
            }
            .sheet(
                isPresented: $showingSignIn,
                onDismiss: { nativeReauthenticationEmail = nil }
            ) {
                AppleIDSignInSheet(prefillEmail: nativeReauthenticationEmail)
                    .kagiEnvironment()
            }
            .sheet(isPresented: $showingAnisetteSheet) {
                AnisetteServerSheet(
                    serverURLString: Binding(
                        get: { settingsStore.anisetteServerURL?.absoluteString ?? "" },
                        set: { settingsStore.anisetteServerURL = URL(string: $0) }
                    )
                )
                .kagiEnvironment()
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        if signingStore.accounts.isEmpty && signingStore.nativeAppleSessions.isEmpty {
            EmptyStateView(
                icon: "person.crop.circle",
                title: "No accounts yet",
                message:
                    "Sign in with an Apple ID to create a native Apple session. Team-specific portal actions require a native Apple session and a checked Team ID."
            )
        } else {
            ScrollView {
                LazyVStack(spacing: 14) {
                    ForEach(signingStore.nativeAppleSessions, id: \.grandSlamCredentials.accountIdentifier.adsid) { session in
                        nativeSessionRow(session)
                    }
                    ForEach(signingStore.accounts, id: \.appleIDEmail) { account in
                        accountRow(account)
                    }
                    perAppSigningCard
                    anisetteCard
                }
                .padding()
            }
        }
    }

    private func nativeSessionRow(_ session: AppleIDNativeSession) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Label(session.email, systemImage: "person.crop.circle.badge.checkmark")
                    .font(.headline)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if session.grandSlamCredentials.accountIdentifier.adsid
                    == signingStore.activeNativeAppleAccountIdentifier
                {
                    StatusPill(text: "Selected", color: Theme.success)
                }
            }
            Text(
                "Native Apple session saved in Keychain. Check a Developer Program team below; imported certificates and profiles are then matched against that account's selected team."
            )
            .font(.caption)
            .foregroundStyle(.secondary)

            Text(
                "Apple does not publish a verified remote-revocation API for this GrandSlam session. Removing it below deletes this device's saved credentials only."
            )
            .font(.caption2)
            .foregroundStyle(.secondary)
            if let accountSecurityURL = URL(string: "https://account.apple.com/") {
                Link(destination: accountSecurityURL) {
                    Label("Manage Apple Account security", systemImage: "arrow.up.right.square")
                        .font(.caption.weight(.medium))
                }
            }

            let accountIdentifier = session.grandSlamCredentials.accountIdentifier.adsid
            let selectedTeam = signingStore.nativeAppleTeamIdentifier(for: session)
            let material = signingStore.nativeAppleSigningMaterialSummary(for: session)
            VStack(alignment: .leading, spacing: 8) {
                Text("Developer team")
                    .font(.subheadline.weight(.medium))
                Button {
                    refreshingNativeTeamsFor = accountIdentifier
                    Task {
                        _ = await signingStore.refreshNativeAppleTeams(for: session)
                        refreshingNativeTeamsFor = nil
                    }
                } label: {
                    HStack(spacing: 6) {
                        if refreshingNativeTeamsFor == accountIdentifier {
                            ProgressView().controlSize(.small)
                        }
                        Text(
                            refreshingNativeTeamsFor == accountIdentifier
                                ? "Loading teams…"
                                : "Load teams from Apple")
                    }
                }
                .font(.caption.weight(.semibold))
                .disabled(refreshingNativeTeamsFor != nil)
                .accessibilityIdentifier("accounts.native.loadTeams")
                if let teams = signingStore.nativeAppleTeams[accountIdentifier], !teams.isEmpty {
                    Menu("Choose an Apple team") {
                        ForEach(teams) { team in
                            Button(
                                "\(team.name) · \(team.membership.rawValue.capitalized)\(team.status.isEmpty ? "" : " · \(team.status)")"
                            ) {
                                nativeTeamDrafts[accountIdentifier] = team.teamIdentifier
                            }
                        }
                    }
                    .font(.caption)
                }
                TextField(
                    "10-character Team ID",
                    text: Binding(
                        get: { nativeTeamDrafts[accountIdentifier] ?? selectedTeam ?? "" },
                        set: { nativeTeamDrafts[accountIdentifier] = $0 }
                    )
                )
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
                .font(.body.monospaced())
                if !signingStore.nativeAppleTeamCandidates.isEmpty {
                    Menu("Use a team from imported signing material") {
                        ForEach(signingStore.nativeAppleTeamCandidates, id: \.self) { candidate in
                            Button(candidate) {
                                nativeTeamDrafts[accountIdentifier] = candidate
                            }
                        }
                    }
                    .font(.caption)
                }
                Button {
                    verifyingNativeTeamFor = accountIdentifier
                    Task {
                        let succeeded = await signingStore.checkAndSelectNativeAppleTeam(
                            nativeTeamDrafts[accountIdentifier] ?? selectedTeam ?? "",
                            for: session)
                        if succeeded {
                            nativeTeamDrafts[accountIdentifier] = signingStore.nativeAppleTeamIdentifier(for: session)
                        }
                        verifyingNativeTeamFor = nil
                    }
                } label: {
                    HStack(spacing: 7) {
                        if verifyingNativeTeamFor == accountIdentifier {
                            ProgressView().controlSize(.small)
                        }
                        Text(selectedTeam == nil ? "Check & select team" : "Refresh team inventory")
                    }
                }
                .disabled(verifyingNativeTeamFor != nil || (nativeTeamDrafts[accountIdentifier] ?? selectedTeam ?? "").isEmpty)
                if let selectedTeam {
                    VStack(alignment: .leading, spacing: 7) {
                        Text("Register a device")
                            .font(.caption.weight(.semibold))
                        TextField(
                            "Device UDID",
                            text: Binding(
                                get: { nativeDeviceUDIDDrafts[accountIdentifier] ?? "" },
                                set: { nativeDeviceUDIDDrafts[accountIdentifier] = $0 }
                            )
                        )
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.caption.monospaced())
                        .accessibilityIdentifier("accounts.native.deviceUDID")
                        TextField(
                            "Device name",
                            text: Binding(
                                get: { nativeDeviceNameDrafts[accountIdentifier] ?? "KagiStore Device" },
                                set: { nativeDeviceNameDrafts[accountIdentifier] = $0 }
                            )
                        )
                        .font(.caption)
                        Button {
                            registeringNativeDeviceFor = accountIdentifier
                            Task {
                                let registered = await signingStore.registerPortalDevice(
                                    udid: nativeDeviceUDIDDrafts[accountIdentifier] ?? "",
                                    name: nativeDeviceNameDrafts[accountIdentifier] ?? "KagiStore Device",
                                    teamIdentifier: selectedTeam,
                                    for: session)
                                if registered {
                                    nativeDeviceUDIDDrafts[accountIdentifier] = ""
                                }
                                registeringNativeDeviceFor = nil
                            }
                        } label: {
                            HStack(spacing: 6) {
                                if registeringNativeDeviceFor == accountIdentifier {
                                    ProgressView().controlSize(.small)
                                }
                                Text(
                                    registeringNativeDeviceFor == accountIdentifier
                                        ? "Registering device…"
                                        : "Register device with Apple")
                            }
                        }
                        .font(.caption.weight(.semibold))
                        .disabled(
                            registeringNativeDeviceFor != nil
                                || (nativeDeviceUDIDDrafts[accountIdentifier] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        )
                        .accessibilityIdentifier("accounts.native.registerDevice")
                        if accountIdentifier == signingStore.activeNativeAppleAccountIdentifier,
                            !signingStore.portalDevices.isEmpty
                        {
                            Text("Registered devices")
                                .font(.caption.weight(.semibold))
                            ForEach(signingStore.portalDevices) { device in
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(device.name)
                                        .font(.caption)
                                    Text(device.udid)
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(.secondary)
                                        .textSelection(.enabled)
                                }
                            }
                        }
                    }
                    let usage = AppleIDAppIDUsageLedger.status(teamIdentifier: selectedTeam)
                    if signingStore.nativeAppleTeamHasInventoryEvidence[accountIdentifier] == true {
                        Label("Team access confirmed · \(selectedTeam)", systemImage: "checkmark.seal.fill")
                            .font(.caption)
                            .foregroundStyle(Theme.success)
                    } else {
                        Label("Team selected · inventory not yet confirmed", systemImage: "info.circle")
                            .font(.caption)
                            .foregroundStyle(Theme.warning)
                        Text(
                            "Apple returned empty App ID and device lists. This can be a new team; membership is not independently confirmed until an inventory item exists."
                        )
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    }
                    Text("\(material.certificateLabels.count) certificate/profile matches · \(material.profileCount) usable profiles")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text(
                        "\(usage.used) of 10 new App IDs recorded here in the last 7 days · \(usage.remaining) remaining by this device's ledger"
                    )
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    if material.certificateLabels.isEmpty {
                        Text("No imported certificate is currently authorized by a valid profile for this team.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(material.certificateLabels.indices, id: \.self) { index in
                            Label(material.certificateLabels[index], systemImage: "checkmark.shield")
                                .font(.caption2)
                                .lineLimit(1)
                        }
                    }
                    if session.grandSlamCredentials.accountIdentifier.adsid
                        == signingStore.activeNativeAppleAccountIdentifier,
                        let refreshedAt = signingStore.portalUsageUpdatedAt
                    {
                        Text(
                            "\(signingStore.portalAppIDs.count) App IDs · \(signingStore.portalDevices.count) devices checked · \(refreshedAt.formatted(date: .abbreviated, time: .shortened))"
                        )
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    }
                } else {
                    Text(
                        "Load teams from Apple to choose a team directly, or enter a Team ID from your existing certificate/profile. KagiStore checks App IDs and devices before saving the selection."
                    )
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                }
                if let portalError = signingStore.nativeAppleTeamErrors[accountIdentifier] {
                    Text(portalError)
                        .font(.caption)
                        .foregroundStyle(Theme.danger)
                }
                if session.grandSlamCredentials.accountIdentifier.adsid
                    == signingStore.activeNativeAppleAccountIdentifier,
                    let cooldown = signingStore.serviceBusyUntil
                {
                    Text("Apple Developer Portal cooldown · \(AppleDeveloperPortalClient.Failure.countdown(to: cooldown))")
                        .font(.caption2)
                        .foregroundStyle(Theme.warning)
                }
            }
            .padding(10)
            .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))

            if signingStore.expiredAppleAccountEmail?.caseInsensitiveCompare(session.email) == .orderedSame
                || session.portalCredentials.isExpired()
            {
                Button("Sign in again") {
                    nativeReauthenticationEmail = session.email
                    showingSignIn = true
                }
                .font(.subheadline.weight(.semibold))
            }

            HStack {
                Button {
                    refreshingNativeSessionFor = accountIdentifier
                    Task {
                        await signingStore.refreshNativeAppleSession(session)
                        refreshingNativeSessionFor = nil
                    }
                } label: {
                    HStack(spacing: 6) {
                        if refreshingNativeSessionFor == accountIdentifier {
                            ProgressView().controlSize(.small)
                        }
                        Text(refreshingNativeSessionFor == accountIdentifier ? "Refreshing…" : "Refresh developer token")
                    }
                }
                .disabled(refreshingNativeSessionFor != nil)
                .accessibilityIdentifier("accounts.native.refreshDeveloperToken")
                if session.grandSlamCredentials.accountIdentifier.adsid
                    != signingStore.activeNativeAppleAccountIdentifier
                {
                    Button("Use this account") {
                        signingStore.selectNativeAppleSession(session)
                    }
                }
                Spacer()
                Button("Remove from this device", role: .destructive) {
                    nativeSessionPendingRemoval = session
                    showingNativeRemovalConfirmation = true
                }
            }
            .font(.subheadline)
        }
        .padding(14)
        .cardStyle()
    }

    /// Apps pinned to an account other than the active one.
    ///
    /// The row exists so a pin cannot be invisible: an app signed by an account
    /// the person forgot they chose is a support question waiting to happen.
    private var perAppSigningCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Per-app signing account", systemImage: "person.2.badge.gearshape")
                .font(.headline)
            if signingStore.perAppAccountIDs.isEmpty {
                Text(
                    "Every app uses the account selected above. Pin an app to another account when the App ID it needs belongs to a different Apple ID."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            } else {
                ForEach(signingStore.perAppAccountIDs.keys.sorted(), id: \.self) { bundle in
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(bundle)
                                .font(.caption.weight(.medium))
                                .lineLimit(1)
                            Text(signingStore.perAppAccountIDs[bundle] ?? "")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 4)
                        Button("Use the default") {
                            signingStore.setSigningAccount(nil, forApp: bundle)
                        }
                        .font(.caption)
                    }
                }
                Text("Removing a pin returns that app to the selected account; it never changes a certificate already imported.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .cardStyle()
        .accessibilityIdentifier("accounts.perAppSigning")
    }

    /// Slack in the rolling App ID allowance, counted by this device.
    private func appIDQuotaRow(_ team: AccountSession.Team) -> some View {
        let ledger = AppleIDAppIDUsageLedger.status(teamIdentifier: team.identifier)
        return LabeledContent("This week's App IDs") {
            Text("\(ledger.remaining) of \(ledger.weeklyLimit) left")
                .foregroundStyle(ledger.remaining <= 2 ? Theme.warning : .secondary)
        }
        .font(.caption)
        .accessibilityIdentifier("accounts.appIDQuota")
    }

    private func accountRow(_ account: AccountSession) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 9) {
                Image(systemName: "person.crop.circle.badge.checkmark")
                    .font(.title3)
                    .foregroundStyle(Theme.accent)
                Text(account.displayEmail)
                    .font(.headline)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Spacer(minLength: 4)
                if account.appleIDEmail == signingStore.activeAccountID {
                    StatusPill(text: "Active", color: Theme.success)
                }
            }
            if let team = account.preferredTeam {
                Text("\(team.name) · Team \(team.identifier)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            if account.teams.count > 1 {
                Picker(
                    "Team",
                    selection: Binding(
                        get: { account.preferredTeamIdentifier ?? account.teams.first?.identifier ?? "" },
                        set: { signingStore.setPreferredTeam($0) }
                    )
                ) {
                    ForEach(account.teams, id: \.identifier) { team in
                        Text(team.name).tag(team.identifier)
                    }
                }
                .font(.caption)
            }
            // What the relay reports is whatever the portal said last; the
            // ledger above is what this device actually created, so the two are
            // shown separately rather than one being passed off as the other.
            if let team = account.preferredTeam {
                appIDQuotaRow(team)
            }
            HStack(spacing: 8) {
                if let team = account.preferredTeam, let used = team.appIDUsed {
                    Label("\(used) App IDs registered", systemImage: "square.stack.3d.up")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    if let limit = team.appIDLimit {
                        Text("of \(limit)")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .foregroundStyle(Theme.accent)
                            .background(Theme.accent.opacity(0.13), in: Capsule())
                    }
                } else {
                    Label(
                        "Usage not reported by the relay",
                        systemImage: "questionmark.circle"
                    )
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                if account.appleIDEmail == signingStore.activeAccountID {
                    Button("Sign out") {
                        signingStore.signOut()
                    }
                    .font(.caption.weight(.semibold))
                } else {
                    Button("Use") {
                        signingStore.switchAccount(to: account)
                    }
                    .font(.caption.weight(.semibold))
                }
            }
        }
        .padding(14)
        .cardStyle()
    }

    private var anisetteCard: some View {
        HStack {
            Image(systemName: "server.rack")
                .foregroundStyle(Theme.accent)
            VStack(alignment: .leading, spacing: 2) {
                Text("Anisette server")
                    .font(.subheadline.weight(.medium))
                Text(settingsStore.anisetteServerURL?.host ?? "Not configured")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Change") { showingAnisetteSheet = true }
                .font(.subheadline)
        }
        .padding(14)
        .cardStyle()
    }
}
