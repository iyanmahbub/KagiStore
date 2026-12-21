import SwiftUI
import KagiStoreKit

/// Tools hub: pairing, JIT, location, certificates shortcuts.
struct ToolsView: View {
    @EnvironmentObject private var signingStore: SigningStore

    /// Deep links (`kagistore://pairing` and friends) open the hub
    /// already sitting on their destination.
    init(initial: ToolDestination? = nil) {
        _path = State(initialValue: initial.map { [$0] } ?? [])
    }

    var body: some View {
        NavigationStack(path: $path) {
            ZStack {
                screenBackground()
                ScrollView {
                    VStack(spacing: 16) {
                        grid
                        statusCard
                    }
                    .padding()
                }
            }
            .navigationTitle("Tools")
            .navigationDestination(for: ToolDestination.self) { destination in
                switch destination {
                case .pairing: PairingView()
                case .jit: JITView()
                case .location: LocationView()
                }
            }
            .sheet(isPresented: $showCertificates) {
                CertificatesView()
            }
        }
    }

    private var grid: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 12),
                            GridItem(.flexible(), spacing: 12)],
                  spacing: 12) {
            ToolTile(icon: "cable.connector",
                     title: "Pairing",
                     subtitle: "Link a device over the tunnel") {
                // NavigationLink can't live inside a Button label; the
                // tiles push through a programmatic path instead.
                path.append(.pairing)
            }
            ToolTile(icon: "bolt.fill",
                     title: "JIT",
                     subtitle: "Enable JIT for a paired app") {
                path.append(.jit)
            }
            ToolTile(icon: "location.fill",
                     title: "Location",
                     subtitle: "Play a GPX route for testing") {
                path.append(.location)
            }
            ToolTile(icon: "lock.shield",
                     title: "Certificates",
                     subtitle: "Manage identities and profiles") {
                showCertificates = true
            }
        }
    }

    @State private var path: [ToolDestination] = []
    @State private var showCertificates = false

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
                StatusPill(text: "Signing",
                           color: signingStore.identities.isEmpty ? Theme.warning : Theme.success)
                Text(signingStore.identities.isEmpty
                     ? "Import a certificate to install"
                     : "\(signingStore.identities.count) certificate(s) ready")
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
}
