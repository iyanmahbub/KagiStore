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

/// Profile Hub: the identity overview and the entries for everything
/// that used to live on its own root tab — Signing Studio, certificates,
/// accounts, tools, sources, and settings. Rows present their destination as a
/// sheet over the hub, matching how the Store presents its secondary
/// screens.
struct ProfileHubView: View {
    @EnvironmentObject private var signingStore: SigningStore
    @Environment(\.dismiss) private var dismiss

    @State private var activeTarget: ProfileTarget?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Profile")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button("Done") { dismiss() }
                    .accessibilityIdentifier("profile.close")
            }
            .padding(.horizontal)
            .padding(.vertical, 12)

            Form {
                Section {
                    identityOverview
                } header: {
                    Text("Profile")
                }

                Section {
                    row(.signing, title: "Signing Studio", icon: "signature")
                    row(.certificates, title: "Certificates & Profiles", icon: "lock.shield")
                    row(.accounts, title: "Accounts", icon: "person.crop.circle")
                } header: {
                    Text("Signing")
                }

                Section {
                    row(.devices, title: "Device Center", icon: "iphone.gen3")
                    row(.installation, title: "Installation & Downloads", icon: "arrow.down.circle")
                    row(.tools, title: "Tools", icon: "wrench.and.screwdriver")
                    row(.sources, title: "Sources", icon: "list.bullet.rectangle")
                    row(.settings, title: "Settings", icon: "gearshape")
                } header: {
                    Text("Device")
                }
            }
            .scrollContentBackground(.hidden)
            .background(screenBackground())
        }
        .background(screenBackground())
        .sheet(item: $activeTarget) { target in
            profileDestination(target)
        }
    }

    private func row(
        _ target: ProfileTarget,
        title: LocalizedStringKey,
        icon: String
    ) -> some View {
        Button {
            activeTarget = target
        } label: {
            Label(title, systemImage: icon)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
        .accessibilityIdentifier("profile.row.\(target.rawValue)")
    }

    /// Signing readiness at a glance: identities decide installs, and
    /// accounts decide whether certificates can be requested.
    private var identityOverview: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                StatusPill(
                    text: signingStore.identities.isEmpty
                        ? "No signing identity"
                        : "Identities stored",
                    color: signingStore.identities.isEmpty
                        ? Theme.warning
                        : Theme.accentSoft)
                Spacer()
                identityCaption
            }
            HStack {
                StatusPill(
                    text: signingStore.accounts.isEmpty
                        ? "Signed out"
                        : "Signed in",
                    color: signingStore.accounts.isEmpty
                        ? Theme.accentSoft
                        : Theme.success)
                Spacer()
                accountCaption
            }
            let certificateAttention = signingStore.identities.filter { identity in
                !CertificateProfileLifecycle.certificateStatus(
                    CertificateProfileLifecycle.IdentityEvidence(identity: identity),
                    revocation: signingStore.revocation[identity.stableReference],
                    certificateDER: identity.certificateDER).isUsable
            }.count
            let profileAttention = signingStore.profiles.filter {
                !CertificateProfileLifecycle.profileStatus($0).isUsable
            }.count
            Label(
                "\(certificateAttention) certificate(s) and \(profileAttention) profile(s) need review",
                systemImage: "clock.badge.exclamationmark")
                .font(.caption)
                .foregroundStyle(certificateAttention + profileAttention == 0 ? Theme.success : Theme.warning)
            Text("Package-specific authorization is rechecked in Signing Studio; stored identities alone do not mean an IPA is ready to sign.")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
    }

    /// Captions as builder branches so each `Text` keeps a single
    /// literal (a ternary of literals would tie `Text`'s initializers).
    @ViewBuilder
    private var identityCaption: some View {
        if signingStore.identities.isEmpty {
            Text("Import a certificate")
                .font(.caption)
                .foregroundStyle(.secondary)
        } else {
            Text("\(signingStore.identities.count) identities")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var accountCaption: some View {
        if signingStore.accounts.isEmpty {
            Text("No Apple ID account")
                .font(.caption)
                .foregroundStyle(.secondary)
        } else {
            Text("\(signingStore.accounts.count) accounts")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}
