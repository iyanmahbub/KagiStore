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
            .sheet(isPresented: $showingSignIn) {
                AppleIDSignInSheet(prefillEmail: nativeReauthenticationEmail)
                    .kagiEnvironment()
            }
            .sheet(isPresented: $showingAnisetteSheet) {
                AnisetteServerSheet(
                    serverURLString: Binding(
                        get: { settingsStore.anisetteServerURL?.absoluteString ?? "" },
                        set: { settingsStore.anisetteServerURL = URL(string: $0) }
                    ))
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
                message: "Sign in with an Apple ID to create a native Apple session. Developer Portal actions remain separately gated.")
        } else {
            ScrollView {
                LazyVStack(spacing: 14) {
                    ForEach(signingStore.nativeAppleSessions, id: \.email) { session in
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
                "Native Apple session saved in Keychain. Sign in again when Apple rejects or expires it; team inventory and issuance remain gated until their authenticated portal contracts are wired and verified."
            )
            .font(.caption)
            .foregroundStyle(.secondary)
            HStack {
                if session.grandSlamCredentials.accountIdentifier.adsid
                    != signingStore.activeNativeAppleAccountIdentifier
                {
                    Button("Use this account") {
                        signingStore.selectNativeAppleSession(session)
                    }
                }
                Button("Sign in again") {
                    nativeReauthenticationEmail = session.email
                    showingSignIn = true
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
