// Copyright (c) KagiStore. All rights reserved.

import Foundation
import Storage
import SwiftData
import SwiftUI

private enum InstallationRoute: String, CaseIterable, Identifiable {
    case automatic = "automatic"
    case localServer = "localServer"
    case remoteOTA = "externalManifest"
    case pairingTunnel = "pairingTunnel"
    case virtualContainer = "virtualContainer"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .automatic: "Automatic"
        case .localServer: "Local Server"
        case .remoteOTA: "Remote OTA"
        case .pairingTunnel: "Pairing Tunnel"
        case .virtualContainer: "Virtual Container"
        }
    }

    var symbol: String {
        switch self {
        case .automatic: "sparkles"
        case .localServer: "lock.desktopcomputer"
        case .remoteOTA: "arrow.up.forward.app"
        case .pairingTunnel: "point.3.connected.trianglepath.dotted"
        case .virtualContainer: "shippingbox"
        }
    }
}

/// A unified route picker backed by the existing local HTTPS, OTA, pairing, and sandbox workflows.
struct InstallationSettingsSection: View {
    let container: AppContainer

    @Query(sort: \StoredLibraryApp.addedAt, order: .reverse)
    private var libraryApps: [StoredLibraryApp]
    @AppStorage("preferredTransportEngine") private var preferredRouteRawValue = InstallationRoute.automatic.rawValue
    @AppStorage("externalManifestURL") private var externalManifestURL = ""
    @AppStorage("installationHandoffDelaySeconds") private var handoffDelaySeconds = 0
    @State private var hasPairingRecord = false
    @State private var hasVirtualContainerProfile = false

    private var preferredRoute: InstallationRoute {
        InstallationRoute(rawValue: preferredRouteRawValue) ?? .automatic
    }

    private var hasSignedArchive: Bool {
        libraryApps.contains { app in
            app.originKind == "signed"
                && app.resolvedArchiveURL.map { FileManager.default.fileExists(atPath: $0.path) } == true
        }
    }

    private var localServerReady: Bool {
        hasSignedArchive && localInstallEntitlementsAvailable
    }

    private var remoteOTAReady: Bool {
        Self.isValidHTTPSManifest(externalManifestURL)
    }

    private var pairingTunnelReady: Bool {
        hasSignedArchive && hasPairingRecord
    }

    private var localInstallEntitlementsAvailable: Bool {
        guard #available(iOS 18.0, *) else { return true }
        return Bundle.main.object(forInfoDictionaryKey: "KagiStoreLocalInstallEntitlementsAvailable") as? Bool ?? false
    }

    /// Automatic mode checks the supported routes in order and ends at the isolated sandbox.
    private var resolvedRoute: InstallationRoute? {
        guard preferredRoute == .automatic else { return preferredRoute }
        if localServerReady { return .localServer }
        if remoteOTAReady { return .remoteOTA }
        if pairingTunnelReady { return .pairingTunnel }
        if hasVirtualContainerProfile { return .virtualContainer }
        return nil
    }

    var body: some View {
        Section {
            Picker("Preferred route", selection: $preferredRouteRawValue) {
                ForEach([
                    InstallationRoute.automatic,
                    .localServer,
                    .remoteOTA,
                    .pairingTunnel,
                    .virtualContainer
                ]) { route in
                    Label(route.title, systemImage: route.symbol).tag(route.rawValue)
                }
            }
            .pickerStyle(.menu)

            if let resolvedRoute {
                LabeledContent(
                    preferredRoute == .automatic ? "Automatic route" : "Selected route",
                    value: resolvedRoute.title
                )
                Text(readinessDescription(for: resolvedRoute))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                NavigationLink {
                    routeDestination(resolvedRoute)
                } label: {
                    Label("Open \(resolvedRoute.title)", systemImage: resolvedRoute.symbol)
                }
            } else {
                ContentUnavailableView(
                    "No installation route is ready",
                    systemImage: "exclamationmark.triangle",
                    description: Text(
                        "Add a signed app, configure a remote HTTPS manifest, or create a container profile."
                    )
                )
                NavigationLink {
                    FilesView(container: container, initialMode: .httpsInstaller)
                } label: {
                    Label("Configure an installer", systemImage: "gearshape")
                }
            }
        } header: {
            Text("Installation Route")
        } footer: {
            Text(
                "Automatic readiness order: local HTTPS when the build and a signed IPA support it, "
                    + "then a configured remote OTA manifest, then a trusted pairing tunnel, and finally "
                    + "the isolated virtual-container workflow."
            )
        }
        .id("installation.route")
        .task {
            normalizeRoutePreference()
            await refreshReadiness()
        }

        Section {
            TextField("Remote OTA HTTPS manifest URL", text: $externalManifestURL)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Stepper(
                "Handoff delay: \(handoffDelaySeconds) seconds",
                value: $handoffDelaySeconds,
                in: 0...30,
                step: 5
            )
            if !externalManifestURL.isEmpty && !remoteOTAReady {
                Label("The manifest must be a valid HTTPS URL.", systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }
            NavigationLink {
                FilesView(container: container, initialMode: .httpsInstaller)
            } label: {
                Label("Local HTTPS, TLS identity & trust profiles", systemImage: "lock.shield")
            }
            Text(
                "Review the host certificate and install trust profiles only on devices you control. "
                    + "The external manifest and its IPA must be reachable by the installing device over HTTPS."
            )
                .font(.footnote)
                .foregroundStyle(.secondary)
        } header: { Text("Installer Trust & Manifests") }
        .id("installation.trust")

        Section {
            LabeledContent("Classic pairing records", value: hasPairingRecord ? "Available" : "Not imported")
            NavigationLink {
                GamesView(container: container)
            } label: {
                Label("Pairing Records, Tunnel Install & JIT", systemImage: "point.3.connected.trianglepath.dotted")
            }
            LabeledContent(
                "Virtual container profiles",
                value: hasVirtualContainerProfile ? "Available" : "Unavailable"
            )
            NavigationLink {
                VirtualContainerListView(container: container)
            } label: {
                Label("Manage Virtual Containers", systemImage: "shippingbox")
            }
        } header: { Text("Pairing & Isolated Workflows") }
        .id("installation.workflows")

        Section {
            Text(
                "The Files console manages transfer authentication and the server lifecycle. "
                    + "Unencrypted HTTP does not protect credentials or files; use a trusted local network."
            )
                .font(.footnote)
                .foregroundStyle(.secondary)
        } header: { Text("Local Transfer Security") }
    }

    @MainActor
    private func normalizeRoutePreference() {
        if preferredRouteRawValue == "offlineLocal" {
            preferredRouteRawValue = InstallationRoute.localServer.rawValue
        } else if InstallationRoute(rawValue: preferredRouteRawValue) == nil {
            preferredRouteRawValue = InstallationRoute.automatic.rawValue
        }
    }

    @MainActor
    private func refreshReadiness() async {
        do {
            let records = try await container.pairingFileStore.records()
            hasPairingRecord = !records.isEmpty
        } catch {
            hasPairingRecord = false
        }
        do {
            let profiles = try container.virtualContainerProfileStore.load()
            hasVirtualContainerProfile = !profiles.isEmpty
        } catch {
            hasVirtualContainerProfile = false
        }
    }

    private func readinessDescription(for route: InstallationRoute) -> String {
        switch route {
        case .automatic:
            "Choose a concrete route below to configure its readiness."
        case .localServer:
            localServerReady
                ? "A signed IPA and local-install entitlement support are available."
                : "A signed IPA and supported local-install entitlement are required; otherwise use Remote OTA."
        case .remoteOTA:
            remoteOTAReady
                ? "A valid HTTPS manifest is saved and ready for handoff."
                : "Save a valid HTTPS manifest URL to use remote OTA."
        case .pairingTunnel:
            pairingTunnelReady
                ? "A signed IPA and an imported pairing record are available."
                : "Import a supported Lockdown or Remote Pairing record and keep a signed IPA in the Library."
        case .virtualContainer:
            hasVirtualContainerProfile
                ? "An isolated profile is available; this runs apps inside the sandbox, not as a device install."
                : "Create or repair a virtual-container profile before using this route."
        }
    }

    @ViewBuilder
    private func routeDestination(_ route: InstallationRoute) -> some View {
        switch route {
        case .automatic, .localServer, .remoteOTA:
            FilesView(container: container, initialMode: .httpsInstaller)
        case .pairingTunnel:
            GamesView(container: container)
        case .virtualContainer:
            VirtualContainerListView(container: container)
        }
    }

    private static func isValidHTTPSManifest(_ value: String) -> Bool {
        guard let components = URLComponents(string: value.trimmingCharacters(in: .whitespacesAndNewlines)),
              components.scheme?.lowercased() == "https",
              components.host?.isEmpty == false,
              components.user == nil,
              components.password == nil,
              components.fragment == nil else {
            return false
        }
        return true
    }
}
