//
//  LocationView.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
import KagiStoreKit

/// Location testing: load a GPX file and play it back.
struct LocationView: View {
    @StateObject private var player = LocationPlayer()

    @State private var showImporter = false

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
        .fileImporter(
            isPresented: $showImporter,
            allowedContentTypes: [.xml, .data],
            allowsMultipleSelection: false
        ) { result in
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
                    Text(state.route.name)
                        .font(.subheadline.weight(.medium))
                    Spacer()
                    Text("\(state.route.points.count) points · \(Int(state.route.duration))s")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .cardStyle()
            } else {
                EmptyStateView(
                    icon: "map",
                    title: "No route loaded",
                    message: "Import a GPX file to preview route playback. "
                        + "Coordinates stay local; this screen does not change device GPS or send the route to another app.")
            }
        }
    }

    private var playbackCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "Playback")

            if let state = player.state, let point = state.currentPoint {
                HStack(spacing: 16) {
                    coordinateLabel("Latitude", value: point.latitude)
                    coordinateLabel("Longitude", value: point.longitude)
                    VStack(alignment: .leading) {
                        Text("Elapsed")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(String(format: "%.1f / %.0f s", state.elapsed, state.route.duration))
                            .font(.system(.body, design: .monospaced))
                    }
                }
            }

            if let message = player.errorMessage {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(Theme.danger)
            }

            if let state = player.state {
                let progress =
                    state.route.duration > 0
                    ? state.elapsed / state.route.duration
                    : 0
                ProgressView(value: min(max(progress, 0), 1))
                    .tint(Theme.accent)

                HStack {
                    PrimaryButton(
                        title: state.isPlaying ? "Stop" : "Start",
                        systemImage: state.isPlaying ? "stop.fill" : "play.fill"
                    ) {
                        if state.isPlaying {
                            player.stop()
                        } else {
                            player.play()
                        }
                    }
                    .frame(maxWidth: 200)
                    Picker("Speed", selection: $player.speed) {
                        Text("1×").tag(1.0)
                        Text("2×").tag(2.0)
                        Text("5×").tag(5.0)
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
        do {
            let route = try GPXRoute.parse(contentsOf: url)
            player.load(route)
        } catch StoreError.decodingFailed(let detail) {
            player.errorMessage = "Could not read that route: \(detail)"
        } catch {
            player.errorMessage = error.localizedDescription
        }
    }
}

/// Observable wrapper around `LocationPlaybackState` for SwiftUI.
///
/// The kit owns route math (`point(at:)`, `advanced(by:)`); this class
/// keeps the timer and the published state the view renders.
@MainActor
final class LocationPlayer: ObservableObject {
    @Published var state: LocationPlaybackState?
    @Published var speed: Double = 1.0
    @Published var errorMessage: String?

    private var timer: Timer?

    var isRunning: Bool { state?.isPlaying ?? false }

    func load(_ route: GPXRoute) {
        stop()
        state = LocationPlaybackState(route: route)
        errorMessage = nil
    }

    func play() {
        guard var current = state, !current.isPlaying else { return }
        current = LocationPlaybackState(
            route: current.route,
            elapsed: current.elapsed,
            isPlaying: true)
        state = current
        let newTimer = Timer.scheduledTimer(
            withTimeInterval: 0.5,
            repeats: true
        ) { [weak self] timer in
            guard self != nil else {
                timer.invalidate()
                return
            }
            Task { @MainActor [weak self] in
                guard let self else { return }
                guard var step = self.state, step.isPlaying else {
                    self.timer?.invalidate()
                    self.timer = nil
                    return
                }
                step = step.advanced(by: 0.5 * self.speed)
                self.state = step
                if !step.isPlaying {
                    self.timer?.invalidate()
                    self.timer = nil
                }
            }
        }
        timer = newTimer
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        if let current = state {
            state = LocationPlaybackState(
                route: current.route,
                elapsed: current.elapsed,
                isPlaying: false)
        }
    }
}
