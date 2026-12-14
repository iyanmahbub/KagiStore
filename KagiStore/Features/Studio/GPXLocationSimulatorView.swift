// Copyright (c) KagiStore. All rights reserved.

import CoreLocation
import Foundation
import MapKit
import Storage
import SwiftUI
import UniformTypeIdentifiers

/// Local GPX route preview with deterministic, simulated coordinate playback.
struct GPXLocationSimulatorView: View {
    let container: AppContainer
    @Bindable var simulation: GPXRouteSimulationController
    @Environment(\.appReduceMotionEnabled) private var reduceMotion
    @State private var showingImporter = false
    @State private var cameraPosition: MapCameraPosition = .automatic
    @State private var statusMessage: String?

    init(container: AppContainer) {
        self.container = container
        self.simulation = container.gpxRouteSimulation
    }

    private var currentPoint: GPXRoutePoint? {
        guard let route = simulation.route else { return nil }
        return GPXRouteSimulator.location(in: route, progress: simulation.progress)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                routeHeader
                routeMap
                playbackControls
                privacyNote
            }
            .padding()
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("GPX Simulator")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showingImporter = true
                } label: {
                    Image(systemName: "square.and.arrow.down")
                }
                .accessibilityLabel("Import GPX file")
            }
        }
        .fileImporter(
            isPresented: $showingImporter,
            allowedContentTypes: [UTType(filenameExtension: "gpx") ?? .xml],
            allowsMultipleSelection: false
        ) { result in
            importRoute(result)
        }
        .onDisappear { simulation.pause() }
        .alert("GPX Simulator", isPresented: Binding(
            get: { statusMessage != nil },
            set: { if !$0 { statusMessage = nil } }
        )) {
            Button("OK", role: .cancel) { statusMessage = nil }
        } message: {
            Text(statusMessage ?? "")
        }
    }

    private var routeHeader: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(simulation.route?.name ?? "Preview a GPX route")
                .font(.title2.bold())
            if let route = simulation.route {
                Text("\(route.points.count) points · \(String(format: "%.2f km", route.distanceMeters / 1_000))")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                Text("Import a GPX track or route to preview its path and play back sample coordinates.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var routeMap: some View {
        ZStack {
            Map(position: $cameraPosition) {
                if let route = simulation.route {
                    MapPolyline(coordinates: coordinates(for: route))
                        .stroke(.blue, lineWidth: 4)
                    if let currentPoint {
                        Annotation("Simulated position", coordinate: coordinate(for: currentPoint)) {
                            Circle()
                                .fill(.orange)
                                .frame(width: 16, height: 16)
                                .overlay { Circle().strokeBorder(.white, lineWidth: 3) }
                                .shadow(color: .black.opacity(0.2), radius: 4)
                        }
                        .annotationTitles(.hidden)
                    }
                }
            }
            .mapControls {
                MapCompass()
                MapScaleView()
            }
            if simulation.route == nil {
                ContentUnavailableView(
                    "No GPX route",
                    systemImage: "map",
                    description: Text("Choose a GPX file to begin.")
                )
                    .padding()
            }
        }
        .frame(height: 300)
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08))
        }
    }

    private var playbackControls: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("Route preview", systemImage: "location.north.line.fill")
                    .font(.headline)
                Spacer()
                Text("\(Int((simulation.progress * 100).rounded()))%")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            ProgressView(value: simulation.progress).tint(.accentColor)
            if reduceMotion, simulation.route != nil {
                Slider(value: $simulation.progress, in: 0...1)
                    .accessibilityLabel("Route position")
                Text("Automatic playback is disabled by Reduce Motion. Scrub to inspect points.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let currentPoint {
                Text(String(format: "%.5f, %.5f", currentPoint.latitude, currentPoint.longitude))
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
                if let elevation = currentPoint.elevationMeters {
                    Text("Elevation · \(Int(elevation.rounded())) m")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Stepper("Playback duration · \(Int(simulation.playbackSeconds)) sec", value: $simulation.playbackSeconds, in: 10...600, step: 10)
            HStack {
                Button {
                    simulation.isPlaying ? simulation.pause() : startPlayback()
                } label: {
                    Label(simulation.isPlaying ? "Pause" : "Play", systemImage: simulation.isPlaying ? "pause.fill" : "play.fill")
                }
                .buttonStyle(.borderedProminent)
                .disabled(simulation.route == nil || reduceMotion)
                Button {
                    simulation.stop()
                } label: {
                    Label("Restart", systemImage: "backward.end.fill")
                }
                .buttonStyle(.bordered)
                .disabled(simulation.route == nil)
            }
        }
        .padding(16)
        .background(.background, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    private var privacyNote: some View {
        Label("Playback is an in-app preview only. It does not spoof Core Location or change the device location.",
              systemImage: "hand.raised")
            .font(.footnote)
            .foregroundStyle(.secondary)
    }

    private func importRoute(_ result: Result<[URL], any Error>) {
        guard case .success(let urls) = result, let url = urls.first else {
            if case .failure(let error) = result { statusMessage = error.localizedDescription }
            return
        }
        do {
            let staged = try SecurityScopedFileCopier.copy(
                from: url,
                to: try SecurityScopedFileCopier.applicationSupportDirectory(),
                preferredName: url.lastPathComponent,
                maximumSize: 10 * 1_024 * 1_024
            )
            defer { try? FileManager.default.removeItem(at: staged) }
            let data = try BoundedFileReader.read(from: staged, maximumSize: 10 * 1_024 * 1_024)
            let parsed = try simulation.load(data)
            focusMap(on: parsed)
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    private func startPlayback() {
        do {
            try simulation.start()
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    private func focusMap(on route: GPXRoute) {
        let latitudes = route.points.map(\.latitude)
        let longitudes = route.points.map(\.longitude)
        guard let minLatitude = latitudes.min(), let maxLatitude = latitudes.max(),
              let minLongitude = longitudes.min(), let maxLongitude = longitudes.max() else { return }
        let center = CLLocationCoordinate2D(
            latitude: (minLatitude + maxLatitude) / 2,
            longitude: (minLongitude + maxLongitude) / 2
        )
        let span = MKCoordinateSpan(
            latitudeDelta: max(0.01, (maxLatitude - minLatitude) * 1.4),
            longitudeDelta: max(0.01, (maxLongitude - minLongitude) * 1.4)
        )
        cameraPosition = .region(MKCoordinateRegion(center: center, span: span))
    }

    private func coordinates(for route: GPXRoute) -> [CLLocationCoordinate2D] {
        route.points.map { coordinate(for: $0) }
    }

    private func coordinate(for point: GPXRoutePoint) -> CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: point.latitude, longitude: point.longitude)
    }
}
