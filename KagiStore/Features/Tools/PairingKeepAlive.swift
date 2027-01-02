//
//  PairingKeepAlive.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//

import AVFAudio
import Foundation
import UIKit

/// Holds a short-lived audio session while the user switches to Settings to
/// approve a computer-free pairing request. This is a best-effort continuity
/// aid only: iOS may still suspend the app, and the pairing host must tolerate
/// a dropped connection and allow the user to retry.
@MainActor
final class PairingKeepAlive {
    private var engine = AVAudioEngine()
    private var player = AVAudioPlayerNode()
    private var isRunning = false
    private var isInterrupted = false
    private var observers: [NSObjectProtocol] = []
    private var retryTask: Task<Void, Never>?

    func start() {
        guard !isRunning else { return }
        guard startAudio() else { return }
        isRunning = true
        observeSystemChanges()
    }

    func stop() {
        guard isRunning || !observers.isEmpty else { return }
        isRunning = false
        isInterrupted = false
        retryTask?.cancel()
        retryTask = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
        stopEngine()
        if player.engine != nil {
            engine.detach(player)
        }
        try? AVAudioSession.sharedInstance().setActive(
            false, options: [.notifyOthersOnDeactivation])
        try? AVAudioSession.sharedInstance().setCategory(.ambient)
    }

    private func startAudio() -> Bool {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try session.setActive(true)

            let format = engine.outputNode.inputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0 else {
                return false
            }
            if player.engine == nil {
                engine.attach(player)
            }
            engine.connect(player, to: engine.mainMixerNode, format: format)

            let frameCount = AVAudioFrameCount(format.sampleRate)
            guard
                let buffer = AVAudioPCMBuffer(
                    pcmFormat: format, frameCapacity: frameCount)
            else { return false }
            buffer.frameLength = frameCount
            if let channels = buffer.floatChannelData {
                for channel in 0..<Int(format.channelCount) {
                    channels[channel].initialize(repeating: 0, count: Int(frameCount))
                }
            } else if let channels = buffer.int16ChannelData {
                for channel in 0..<Int(format.channelCount) {
                    channels[channel].initialize(repeating: 0, count: Int(frameCount))
                }
            }

            try engine.start()
            player.scheduleBuffer(buffer, at: nil, options: [.loops])
            player.play()
            return true
        } catch {
            stopEngine()
            return false
        }
    }

    private var isPlaying: Bool {
        engine.isRunning && player.isPlaying
    }

    private func stopEngine() {
        player.stop()
        engine.stop()
    }

    private func resume(after reason: String, force: Bool = false) {
        guard isRunning, !isInterrupted, force || !isPlaying else { return }
        retryTask?.cancel()
        retryTask = nil
        if restart() { return }
        retryTask = Task { [weak self] in
            for delay in [0.5, 1.0, 2.0] {
                do {
                    try await Task.sleep(for: .seconds(delay))
                } catch {
                    return
                }
                guard let self, !Task.isCancelled,
                    self.isRunning, !self.isInterrupted, !self.isPlaying
                else { return }
                if self.restart() { return }
            }
            // The host remains retryable; never treat a keep-alive failure as
            // a pairing failure or claim that background execution is assured.
            _ = reason
        }
    }

    private func restart() -> Bool {
        stopEngine()
        return startAudio()
    }

    private func observeSystemChanges() {
        let center = NotificationCenter.default
        func observe(
            _ name: Notification.Name,
            handler: @escaping @MainActor (PairingKeepAlive, Notification) -> Void
        ) {
            observers.append(
                center.addObserver(
                    forName: name, object: nil, queue: .main
                ) { [weak self] note in
                    Task { @MainActor in
                        guard let self else { return }
                        handler(self, note)
                    }
                })
        }

        observe(AVAudioSession.interruptionNotification) { owner, note in
            let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            switch raw.flatMap(AVAudioSession.InterruptionType.init) {
            case .began:
                owner.isInterrupted = true
                owner.retryTask?.cancel()
                owner.retryTask = nil
            case .ended:
                let wasInterrupted = owner.isInterrupted
                owner.isInterrupted = false
                owner.resume(after: "audio interruption", force: wasInterrupted)
            default:
                break
            }
        }

        observe(AVAudioSession.routeChangeNotification) { owner, _ in
            owner.resume(after: "audio route change")
        }

        observe(.AVAudioEngineConfigurationChange) { owner, note in
            guard (note.object as? AVAudioEngine) === owner.engine else { return }
            owner.resume(after: "audio engine configuration change")
        }

        observe(AVAudioSession.mediaServicesWereResetNotification) { owner, _ in
            guard owner.isRunning else { return }
            owner.engine = AVAudioEngine()
            owner.player = AVAudioPlayerNode()
            owner.isInterrupted = false
            owner.resume(after: "media services reset", force: true)
        }

        observe(UIApplication.didBecomeActiveNotification) { owner, _ in
            owner.isInterrupted = false
            owner.resume(after: "app became active")
        }
    }
}
