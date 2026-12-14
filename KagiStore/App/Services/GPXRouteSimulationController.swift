// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import Observation
import Storage

/// Shared in-app GPX playback state used by the Studio screen and automation intents.
@MainActor @Observable
final class GPXRouteSimulationController {
    private(set) var route: GPXRoute?
    var progress = 0.0
    var playbackSeconds = 60.0
    private(set) var isPlaying = false
    @ObservationIgnored private var playbackTask: Task<Void, Never>?

    @discardableResult
    func load(_ data: Data) throws -> GPXRoute {
        let parsed = try GPXRouteSimulator.parse(data)
        pause()
        route = parsed
        progress = 0
        return parsed
    }

    func start(data: Data? = nil) throws {
        if let data { _ = try load(data) }
        guard route != nil else {
            throw KagiError.invalidInput("Choose a GPX route before starting simulation.")
        }
        if progress >= 1 { progress = 0 }
        playbackTask?.cancel()
        isPlaying = true
        playbackTask = Task { @MainActor in
            while progress < 1, !Task.isCancelled {
                do {
                    try await Task.sleep(for: .milliseconds(500))
                } catch {
                    break
                }
                guard isPlaying, !Task.isCancelled else { break }
                progress = min(1, progress + 0.5 / playbackSeconds)
            }
            if progress >= 1 { isPlaying = false }
        }
    }

    func pause() {
        playbackTask?.cancel()
        playbackTask = nil
        isPlaying = false
    }

    func stop(resetProgress: Bool = true) {
        pause()
        if resetProgress { progress = 0 }
    }
}
