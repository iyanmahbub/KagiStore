//
//  ToolsView.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
import KagiStoreKit

/// Tools hub: pairing, JIT, location, certificates shortcuts.
struct ToolsView: View {
    @EnvironmentObject private var signingStore: SigningStore

    /// Deep links (`kagistore://pairing` and friends) open the requested
    /// destination directly instead of registering a dynamic stack route.
    private let initial: ToolDestination?
    @State private var showCertificates = false

    init(initial: ToolDestination? = nil) {
        self.initial = initial
    }

    var body: some View {
        NavigationStack {
            rootContent
        }
        .sheet(isPresented: $showCertificates) {
            CertificatesView()
                .kagiEnvironment()
        }
    }

    /// One erased root type keeps the stack's root metadata stable whether
    /// this is the hub or a deep-linked destination.
    private var rootContent: AnyView {
        if let initial {
            return destinationView(initial)
        }
        return AnyView(home)
    }

    private var home: some View {
        ZStack {
            screenBackground()
            ScrollView {
                VStack(spacing: 16) {
                    grid
                    statusCard
                    capabilitiesCard
                }
                .padding()
            }
        }
        .navigationTitle("Tools")
    }

    /// The union of the workflows this family of tools is expected to offer,
    /// with the ones this build cannot run stated rather than implied.
    private var capabilitiesCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Capabilities")
                .font(.headline)
            Text(CompanionCapabilityCatalogue.summary)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(CompanionCapabilityCatalogue.Availability.allCases, id: \.self) { level in
                if level != .native {
                    Text(CompanionCapabilityCatalogue.explanation(for: level))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .cardStyle()
    }

    private var grid: some View {
        LazyVGrid(
            columns: [
                GridItem(.flexible(), spacing: 12),
                GridItem(.flexible(), spacing: 12),
            ],
            spacing: 12
        ) {
            toolLink(
                icon: "cable.connector",
                title: "Pairing",
                subtitle: "Link a device over the tunnel",
                destination: .pairing)
            toolLink(
                icon: "bolt.fill",
                title: "JIT",
                subtitle: "Review JIT readiness and diagnostics",
                destination: .jit)
            toolLink(
                icon: "location.fill",
                title: "Location",
                subtitle: "Preview GPX route playback locally",
                destination: .location)
            Button {
                showCertificates = true
            } label: {
                ToolTile(
                    icon: "lock.shield",
                    title: "Certificates",
                    subtitle: "Manage identities and profiles")
            }
            .buttonStyle(.plain)
            toolLink(
                icon: "arrow.down.doc",
                title: "Activity",
                subtitle: "Downloads, installs, and diagnostics",
                destination: .activity)
            toolLink(
                icon: "folder",
                title: "Files",
                subtitle: "Browse and manage local workspace",
                destination: .files)
            toolLink(
                icon: "externaldrive.badge.person.crop",
                title: "Backup & Restore",
                subtitle: "Protect and restore KagiStore data",
                destination: .backup)
            toolLink(
                icon: "waveform.path.ecg",
                title: "Device Diagnostics",
                subtitle: "Review privacy-safe device and app state",
                destination: .diagnostics)
            toolLink(
                icon: "checkmark.seal",
                title: "Self-Test",
                subtitle: "Run on-device subsystem checks",
                destination: .selfTest)
            toolLink(
                icon: "doc.viewfinder",
                title: "IPA Inspector",
                subtitle: "Metadata, profiles, entitlements, and archive checks",
                destination: .ipaInspector)
            toolLink(
                icon: "slider.horizontal.3",
                title: "IPA Editor",
                subtitle: "Edit metadata and trim package components",
                destination: .ipaEditor)
            toolLink(
                icon: "puzzlepiece.extension",
                title: "Tweak Manager",
                subtitle: "Manage per-app tweaks, recovery and injection",
                destination: .tweaks)
            toolLink(
                icon: "bolt.horizontal.circle",
                title: "Automation",
                subtitle: "Review App Intents and refresh sources",
                destination: .automation)
            toolLink(
                icon: "link.badge.plus",
                title: "URL Scheme Lab",
                subtitle: "Resolve a link before iOS opens it",
                destination: .urlScheme)
            toolLink(
                icon: "square.on.square",
                title: "Batch Clone",
                subtitle: "Copies with their own identifiers",
                destination: .batchClone)
        }
    }

    /// Each link carries a concrete erased screen, not a typed path value
    /// that must be resolved by a NavigationStack destination processor.
    private func toolLink(
        icon: String,
        title: String,
        subtitle: String,
        destination: ToolDestination
    ) -> AnyView {
        AnyView(
            NavigationLink {
                destinationView(destination)
                    .kagiEnvironment()
            } label: {
                ToolTile(icon: icon, title: title, subtitle: subtitle)
            }
            .buttonStyle(.plain)
        )
    }

    private func destinationView(_ destination: ToolDestination) -> AnyView {
        switch destination {
        case .pairing: AnyView(PairingView())
        case .jit: AnyView(JITView())
        case .location: AnyView(LocationView())
        case .activity: AnyView(ActivityView())
        case .files: AnyView(FilesView())
        case .backup: AnyView(BackupView())
        case .diagnostics: AnyView(DeviceDiagnosticsView())
        case .selfTest: AnyView(SelfTestRunnerView())
        case .ipaInspector: AnyView(IPAInspectionView())
        case .ipaEditor: AnyView(IPAEditorView())
        case .tweaks: AnyView(TweaksView())
        case .automation: AnyView(AutomationView())
        case .urlScheme: AnyView(URLSchemeTesterView())
        case .batchClone: AnyView(BatchCloneView())
        }
    }

    private var statusCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: "Status")
            HStack {
                StatusPill(text: "Loopback", color: Theme.accentSoft)
                Text("Generated on demand in Settings")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
            }
            HStack {
                StatusPill(
                    text: "Signing",
                    color: signingStore.identities.isEmpty ? Theme.warning : Theme.success)
                Text(
                    signingStore.identities.isEmpty
                        ? "Import a certificate to install"
                        : "\(signingStore.identities.count) certificate(s) ready"
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                Spacer()
            }
        }
        .cardStyle()
    }
}

enum ToolDestination: Hashable {
    case pairing
    case jit
    case location
    case activity
    case files
    case backup
    case diagnostics
    case selfTest
    case ipaInspector
    case ipaEditor
    case tweaks
    case automation
    case urlScheme
    case batchClone
}
