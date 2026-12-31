//
//  ProfileHubView.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
import KagiStoreKit

/// Screens the Profile Hub orbit presents: the hub itself plus the
/// destinations that retired their root tabs (Certificates, Tools,
/// Devices, Settings) plus Sources and the studio/accounts entries it hosts.
enum ProfileTarget: String, Identifiable, CaseIterable {
    case hub
    case signing
    case certificates
    case accounts
    case tools
    case devices
    case installation
    case sources
    case settings
    case diagnostics

    var id: String { rawValue }
}

/// One presentation request for the Profile Hub orbit: which screen to
/// show and, for Tools, which destination a deep link asked to open
/// first. Owned by the environment so deep links and the toolbar
/// button share a single path.
struct ProfileSheetRequest: Identifiable {
    let target: ProfileTarget
    let tool: ToolDestination?

    init(target: ProfileTarget, tool: ToolDestination? = nil) {
        self.target = target
        self.tool = tool
    }

    var id: String {
        target.rawValue + "." + (tool.map { "\($0)" } ?? "-")
    }
}

/// The single builder for Profile Hub destinations, shared by the root
/// shell (deep links) and the hub's own rows so a screen is never
/// constructed two different ways. `AnyView` is an intentional type-erasure
/// boundary: ProfileHubView presents destinations with this same builder, so
/// returning an opaque result here would make its generic view metadata
/// recursively contain itself during launch.
@MainActor
func profileDestination(
    _ target: ProfileTarget,
    tool: ToolDestination? = nil
) -> AnyView {
    switch target {
    case .hub:
        AnyView(ProfileHubView())
    case .signing:
        AnyView(SigningModeSheet())
    case .certificates:
        AnyView(CertificatesView())
    case .accounts:
        AnyView(AccountsView())
    case .tools:
        AnyView(ToolsView(initial: tool))
    case .devices:
        AnyView(DevicesView())
    case .installation:
        AnyView(InstallationView())
    case .sources:
        AnyView(SourcesView())
    case .settings:
        AnyView(SettingsView())
    case .diagnostics:
        AnyView(DiagnosticLogsView())
    }
}

private struct SigningModeSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Signing Mode")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button("Done") { dismiss() }
            }
            .padding(.horizontal)
            .padding(.vertical, 12)
            SigningModeView()
        }
        .background(screenBackground())
    }
}

/// Profile Hub: the account sheet, built the way the App Store's account sheet
/// is — who you are and what you can sign with at the top, the destinations you
/// would otherwise hunt for in a grid of cards, and the app's own settings
/// inline, because a sheet that says "Settings is somewhere else" is a sheet
/// that wasted the trip.
///
/// Everything here reads arrays and the kit's pure lifecycle checks; nothing
/// opens Keychain, the network, or biometrics while the sheet is being built. A
/// store that failed to load is an empty store, and an empty store is an honest
/// "nothing imported yet" rather than a crash — which is what the environment
/// injection at the presentation boundary guarantees in the first place.
struct ProfileHubView: View {
    @EnvironmentObject private var environment: AppEnvironment
    @EnvironmentObject private var signingStore: SigningStore
    @EnvironmentObject private var appearance: AppearanceStore
    @Environment(\.dismiss) private var dismiss

    @AppStorage(AppPreferences.hapticsKey) private var hapticsEnabled = true
    @AppStorage(AppPreferences.faceIDLockKey) private var faceIDLockEnabled = false
    @AppStorage(AppPreferences.onboardingCompletedKey) private var onboardingCompleted = false
    @AppStorage(AppPreferences.expiryRemindersKey) private var expiryRemindersEnabled = true

    @State private var activeRequest: ProfileSheetRequest?
    @State private var showSignIn = false
    @State private var reminderNotice: String?

    private var account: AccountSession? { signingStore.accounts.first }

    private var certificatesNeedingReview: Int {
        let certificates = signingStore.identities.filter { identity in
            !CertificateProfileLifecycle.certificateStatus(
                CertificateProfileLifecycle.IdentityEvidence(identity: identity),
                revocation: signingStore.revocation[identity.stableReference],
                certificateDER: identity.certificateDER
            ).isUsable
        }.count
        let profiles = signingStore.profiles.filter {
            !CertificateProfileLifecycle.profileStatus($0).isUsable
        }.count
        return certificates + profiles
    }

    var body: some View {
        NavigationStack {
            Form {
                accountSection
                destinationsSection
                appSettingsSection
            }
            .navigationTitle("Account")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                        .accessibilityIdentifier("profile.close")
                }
            }
            .sheet(item: $activeRequest) { request in
                // Every destination is handed the stores explicitly. A row's
                // destination is a sheet over a sheet, and a store read that
                // finds nothing traps instead of degrading.
                profileDestination(request.target, tool: request.tool)
                    .kagiEnvironment()
            }
            .sheet(isPresented: $showSignIn) {
                AppleIDSignInSheet()
                    .kagiEnvironment()
            }
            .onChange(of: expiryRemindersEnabled) { _, enabled in
                Task { await applyExpiryReminderPreference(enabled) }
            }
            .task {
                // Permission is asked here rather than at launch: the switch is
                // on this screen, so this is where it means something.
                if expiryRemindersEnabled {
                    await applyExpiryReminderPreference(true)
                }
            }
        }
    }

    // MARK: - Account

    private var accountSection: some View {
        Section {
            HStack(spacing: 14) {
                Image(systemName: "person.crop.circle.fill")
                    .font(.system(size: 52, weight: .regular))
                    .foregroundStyle(Theme.accent)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(account?.appleIDEmail ?? "Not signed in")
                        .font(.headline)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                        .accessibilityIdentifier("profile.account.identity")
                    Text(accountFooter)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 6) {
                        StatusPill(
                            text: signingStore.identities.isEmpty
                                ? "No signing identity"
                                : "\(signingStore.identities.count) identities",
                            color: signingStore.identities.isEmpty
                                ? Theme.warning
                                : Theme.success)
                        StatusPill(
                            text: certificatesNeedingReview == 0
                                ? "Certificates healthy"
                                : "\(certificatesNeedingReview) need review",
                            color: certificatesNeedingReview == 0
                                ? Theme.success
                                : Theme.warning)
                    }
                }
            }
            .padding(.vertical, 6)

            activeCertificateRow

            if account == nil {
                Button {
                    showSignIn = true
                } label: {
                    Label("Sign in with Apple ID", systemImage: "person.badge.key")
                }
                .accessibilityIdentifier("profile.signIn")
            } else {
                Button {
                    activeRequest = ProfileSheetRequest(target: .accounts)
                } label: {
                    Label("Manage Accounts & Teams", systemImage: "person.2")
                }
            }
        } header: {
            Text("Apple ID & Signing Profile")
        } footer: {
            Text(
                "Stored identities decide installs; the account decides whether certificates can be requested. Neither is uploaded anywhere."
            )
        }
    }

    /// The certificate an install would use right now, under the account that
    /// can replace it. The App Store's account sheet shows the payment method the
    /// same way: the thing every later action depends on, before the list.
    @ViewBuilder
    private var activeCertificateRow: some View {
        if let identity = signingStore.identities.first {
            Button {
                activeRequest = ProfileSheetRequest(target: .certificates)
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "checkmark.shield.fill")
                        .font(.system(size: 20, weight: .medium))
                        .foregroundStyle(isUsable(identity) ? Theme.success : Theme.warning)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(identity.label)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(certificateSubtitle(identity))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    StatusPill(
                        text: isUsable(identity) ? "Valid" : "Needs review",
                        color: isUsable(identity) ? Theme.success : Theme.warning)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(
                "Active signing certificate: \(identity.label). \(certificateSubtitle(identity)). \(isUsable(identity) ? "Valid" : "Needs review")."
            )
            .accessibilityHint("Opens Certificates and Profiles.")
            .accessibilityIdentifier("profile.activeCertificate")
        } else {
            Button {
                activeRequest = ProfileSheetRequest(target: .certificates)
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "lock.shield")
                        .font(.system(size: 20, weight: .medium))
                        .foregroundStyle(Theme.accent)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("No signing identity")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.primary)
                        Text("Import a .p12 certificate to sign apps")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("profile.activeCertificate.empty")
        }
    }

    private func isUsable(_ identity: PKCS12Identity) -> Bool {
        CertificateProfileLifecycle.certificateStatus(
            CertificateProfileLifecycle.IdentityEvidence(identity: identity),
            revocation: signingStore.revocation[identity.stableReference],
            certificateDER: identity.certificateDER
        ).isUsable
    }

    private func certificateSubtitle(_ identity: PKCS12Identity) -> String {
        let team = identity.teamIdentifier.map { "Team \($0)" }
        let expiry = Theme.relativeExpiry(identity.notAfter)
        return [team, expiry].compactMap { $0 }.joined(separator: " · ")
    }

    private var accountFooter: String {
        guard let account else { return "No Apple ID account stored" }
        guard let team = account.preferredTeam else { return "No team selected" }
        return "Team: \(team.name)"
    }

    // MARK: - Destinations

    private var destinationsSection: some View {
        Section {
            destinationCard(.accounts, title: "Accounts", icon: "person.2.badge.key")
            destinationCard(
                .certificates, title: "Certificates & Self-Heal", icon: "lock.shield")
            destinationCard(.sources, title: "Sources", icon: "rectangle.stack")
            destinationCard(.devices, title: "Devices & Loopback", icon: "iphone.gen3")
            destinationCard(
                .tools, title: "JIT & Containers", icon: "bolt.horizontal.circle",
                tool: .jit)
            destinationCard(
                .tools, title: "Files & Backup", icon: "externaldrive", tool: .backup)
            destinationCard(.signing, title: "Signing Studio", icon: "signature")
            destinationCard(.installation, title: "Installation", icon: "arrow.down.circle")
            destinationCard(.settings, title: "All Settings", icon: "gearshape")
            destinationCard(
                .diagnostics, title: "Diagnostic Logs", icon: "text.alignleft")
        } header: {
            Text("Go To")
        }
    }

    /// A full-width destination row keeps the account sheet scannable on iPhone
    /// and avoids the cramped adaptive grid used by the previous cards.
    private func destinationCard(
        _ target: ProfileTarget,
        title: LocalizedStringKey,
        icon: String,
        tool: ToolDestination? = nil
    ) -> some View {
        Button {
            AppHaptics.selection()
            activeRequest = ProfileSheetRequest(target: target, tool: tool)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(Theme.accent)
                    .frame(width: 38, height: 38)
                    .background(
                        Theme.cardBackground,
                        in: RoundedRectangle(cornerRadius: 11, style: .continuous)
                    )
                    .accessibilityHidden(true)

                Text(title)
                    .font(.body)
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)

                Spacer(minLength: 8)

                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
            .padding(.vertical, 5)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(
            target == .settings
                ? "profile.row.settings"
                : target == .sources
                    ? "profile.row.sources"
                    : "profile.card.\(target.rawValue).\(tool.map { "\($0)" } ?? "root")"
        )
    }

    // MARK: - App settings

    private var appSettingsSection: some View {
        Section {
            Picker(
                selection: Binding(
                    get: { appearance.visualTheme },
                    set: {
                        AppHaptics.selection()
                        appearance.setVisualTheme($0)
                    })
            ) {
                ForEach(VisualTheme.allCases) { theme in
                    Text(theme.titleKey).tag(theme)
                }
            } label: {
                Label("Appearance", systemImage: "paintpalette")
            }
            .accessibilityIdentifier("profile.setting.appearance")

            Toggle(isOn: pureOLEDBinding) {
                Label("Pure OLED Theme", systemImage: "moon.stars")
            }
            .accessibilityIdentifier("profile.setting.oled")

            Toggle(isOn: $hapticsEnabled) {
                Label("Haptics", systemImage: "hand.tap")
            }
            .onChange(of: hapticsEnabled) { _, enabled in
                if enabled { AppHaptics.selection() }
            }
            .accessibilityIdentifier("profile.setting.haptics")

            Toggle(isOn: $expiryRemindersEnabled) {
                Label("Expiry Reminders", systemImage: "bell.badge")
            }
            .onChange(of: expiryRemindersEnabled) { _, _ in
                AppHaptics.selection()
            }
            .accessibilityIdentifier("profile.setting.expiryReminders")

            Toggle(isOn: $faceIDLockEnabled) {
                Label("Face ID Lock", systemImage: "faceid")
            }
            .onChange(of: faceIDLockEnabled) { _, _ in
                AppHaptics.selection()
            }
            .accessibilityIdentifier("profile.setting.faceID")

            Button(role: .destructive) {
                onboardingCompleted = false
                environment.guidedSetupRequested = true
                dismiss()
            } label: {
                Label("Reset Onboarding", systemImage: "arrow.counterclockwise")
            }
            .accessibilityIdentifier("profile.setting.resetOnboarding")
        } header: {
            Text("App Settings")
        } footer: {
            if let reminderNotice {
                Text(reminderNotice)
            } else {
                Text(
                    "Expiry reminders are local notifications, posted three days and one day before a profile lapses. Face ID locks the app on the next launch; a device with no passcode or biometrics is let through."
                )
            }
        }
    }

    /// Pure OLED is the `oled` theme under its own switch, because it is the one
    /// appearance people turn on for the battery and off for the contrast.
    private var pureOLEDBinding: Binding<Bool> {
        Binding(
            get: { appearance.visualTheme == .oled },
            set: { enabled in
                appearance.setVisualTheme(enabled ? .oled : .system)
            })
    }

    /// Turning reminders on asks for permission once and schedules the standard
    /// lead times; turning them off removes what was scheduled.
    @MainActor
    private func applyExpiryReminderPreference(_ enabled: Bool) async {
        let scheduler = ExpiryNotificationScheduler.shared
        guard enabled else {
            await scheduler.removeAll()
            reminderNotice = "Expiry reminders are off; nothing is scheduled."
            return
        }
        let granted = await scheduler.requestAuthorizationIfNeeded()
        guard granted else {
            reminderNotice = "Notifications are not allowed for KagiStore. Enable them in iOS Settings."
            expiryRemindersEnabled = false
            return
        }
        scheduler.setLeadTimes([.threeDays, .oneDay])
        reminderNotice = "Expiry reminders are on: three days and one day before a profile lapses."
    }
}
