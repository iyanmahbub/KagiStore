import SwiftUI
import KagiStoreKit

/// Location testing: load a GPX file and play it back.
struct LocationView: View {
    @StateObject private var player = LocationPlayer()

    @State private var showImporter = false
    @State private var routeName = ""

    var body: some View {
        ZStack {
            screenBackground()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    routeCard
                    playbackCard
                }
                .padding()
            }
        }
        .navigationTitle("Location")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showImporter = true
                } label: {
                    Label("Import GPX", systemImage: "map")
                }
            }
        }
        .fileImporter(isPresented: $showImporter,
                      allowedContentTypes: [.xml, .data],
                      allowsMultipleSelection: false) { result in
            guard case .success(let urls) = result, let url = urls.first else { return }
            loadRoute(from: url)
        }
    }

    private var routeCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: "Route")
            if let state = player.state {
                HStack {
                    Image(systemName: "point.topleft.down.curvedto.point.bottomright.up")
                        .foregroundStyle(Theme.accent)
                    Text(state.track.name)
                        .font(.subheadline.weight(.medium))
                    Spacer()
                    Text("\(state.track.points.count) points")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .cardStyle()
            } else {
                EmptyStateView(
                    icon: "map",
                    title: "No route loaded",
                    message: "Import a GPX file to simulate movement. Routes are parsed locally and never leave the device.")
            }
        }
    }

    private var playbackCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "Playback")

            if player.state != nil, let coordinate = player.currentCoordinate {
                HStack(spacing: 16) {
                    coordinateLabel("Latitude", value: coordinate.latitude)
                    coordinateLabel("Longitude", value: coordinate.longitude)
                }
            }

            if let message = player.errorMessage {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(Theme.danger)
            }

            if let state = player.state {
                ProgressView(value: state.progress)
                    .tint(Theme.accent)

                HStack {
                    PrimaryButton(title: player.isRunning ? "Stop" : "Start",
                                  systemImage: player.isRunning ? "stop.fill" : "play.fill") {
                        if player.isRunning {
                            player.stop()
                        } else {
                            player.play(state.track)
                        }
                    }
                    .frame(maxWidth: 200)
                    Picker("Speed", selection: $player.speed) {
                        ForEach(LocationPlaybackState.Speed.allCases) { speed in
                            Text(speed.label).tag(speed)
                        }
                    }
                    .pickerStyle(.segmented)
                }
            }
        }
    }

    private func coordinateLabel(_ title: String, value: Double) -> some View {
        VStack(alignment: .leading) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(String(format: "%.6f", value))
                .font(.system(.body, design: .monospaced))
        }
    }

    private func loadRoute(from url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url) else { return }
        do {
            let track = try GPXRoute.parse(data)
            routeName = track.name
            player.load(track)
        } catch GPXRoute.ParseError.noTrack {
            player.errorMessage = "That file has no track points."
        } catch GPXRoute.ParseError.unreadable {
            player.errorMessage = "Could not read the GPX data."
        } catch {
            player.errorMessage = error.localizedDescription
        }
    }
}

/// Observable wrapper around `GPXPlayback` for SwiftUI.
@MainActor
final class LocationPlayer: ObservableObject {
    @Published var state: LocationPlaybackState?
    @Published var isRunning = false
    @Published var speed: LocationPlaybackState.Speed = .normal
    @Published var errorMessage: String?
    @Published private(set) var currentCoordinate: GPXCoordinate?

    private var timer: Timer?
    private var playback: GPXPlayback?

    func load(_ track: GPXTrack) {
        stop()
        playback = GPXPlayback(track: track)
        state = playback?.state()
        currentCoordinate = track.points.first
        errorMessage = nil
    }

    func play(_ track: GPXTrack) {
        stop()
        let player = GPXPlayback(track: track)
        playback = player
        isRunning = true
        let newTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { timer in
            Task { @MainActor [weak self] in
                guard let self else { timer.invalidate(); return }
                guard let coordinate = self.playback?.tick(date: Date(), speed: self.speed) else {
                    timer.invalidate()
                    self.isRunning = false
                    return
                }
                self.currentCoordinate = coordinate
                self.state = self.playback?.state()
            }
        }
        timer = newTimer
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        isRunning = false
        playback?.reset()
        state = playback.map { $0.state() } ?? state
    }
}
