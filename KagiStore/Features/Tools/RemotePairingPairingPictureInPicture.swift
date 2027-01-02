//
//  RemotePairingPairingPictureInPicture.swift
//  KagiStore
//
//  Copyright © 2027 KagiStore. All rights reserved.
//
import AVFoundation
import AVKit
import CoreMedia
import CoreVideo
import Foundation
import UIKit

/// Presents the actual pairing status/code as a sample-buffer video surface
/// so the user can keep it visible in PiP while completing Settings hand-off.
/// No silent-audio or synthetic keep-alive is used.
@MainActor
final class RemotePairingPairingPictureInPicture: NSObject,
    AVPictureInPictureControllerDelegate,
    AVPictureInPictureSampleBufferPlaybackDelegate
{
    private static let width = 640
    private static let height = 360

    private let displayLayer = AVSampleBufferDisplayLayer()
    private var pictureInPicture: AVPictureInPictureController?
    private var possibleObservation: NSKeyValueObservation?
    private var frameTimer: Timer?
    private var formatDescription: CMVideoFormatDescription?
    private var controlTimebase: CMTimebase?
    private var title = "Pair with KagiStore"
    private var detail = "Open Settings and choose Pair with KagiStore."
    private var code: String?
    private var didRequestStart = false
    private var stopped = false
    var onStatus: ((String) -> Void)?

    func start() {
        guard pictureInPicture == nil else { return }
        guard AVPictureInPictureController.isPictureInPictureSupported() else {
            onStatus?("Picture-in-Picture is not supported on this device.")
            return
        }
        do {
            // Apple's PiP background playback contract requires a playback
            // audio-session category. No audio track or silent keep-alive is used.
            try AVAudioSession.sharedInstance().setCategory(
                .playback, mode: .moviePlayback, options: [.mixWithOthers])
            try AVAudioSession.sharedInstance().setActive(true)
        } catch {
            onStatus?("Picture-in-Picture could not activate its playback session: " + error.localizedDescription)
            return
        }

        displayLayer.videoGravity = .resizeAspect
        var timebase: CMTimebase?
        guard
            CMTimebaseCreateWithSourceClock(
                allocator: kCFAllocatorDefault,
                sourceClock: CMClockGetHostTimeClock(),
                timebaseOut: &timebase) == noErr,
            let timebase
        else {
            try? AVAudioSession.sharedInstance().setActive(
                false, options: [.notifyOthersOnDeactivation])
            onStatus?("Picture-in-Picture could not prepare its playback clock.")
            return
        }
        CMTimebaseSetTime(timebase, time: .zero)
        CMTimebaseSetRate(timebase, rate: 1)
        controlTimebase = timebase
        displayLayer.controlTimebase = timebase

        let source = AVPictureInPictureController.ContentSource(
            sampleBufferDisplayLayer: displayLayer,
            playbackDelegate: self)
        let controller = AVPictureInPictureController(contentSource: source)
        controller.delegate = self
        pictureInPicture = controller

        possibleObservation = controller.observe(
            \.isPictureInPicturePossible,
            options: [.initial, .new]
        ) { [weak self] _, _ in
            Task { @MainActor in self?.startIfRequested() }
        }

        enqueueFrame()
        frameTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.enqueueFrame() }
        }
    }

    func update(detail: String, code: String?) {
        self.detail = detail
        self.code = code
        enqueueFrame()
        pictureInPicture?.invalidatePlaybackState()
    }

    /// Call from the user's explicit "Show in Picture in Picture" tap.
    func requestStart() {
        guard !stopped, let pictureInPicture else {
            onStatus?("Picture-in-Picture is unavailable. Keep the pairing screen open in the foreground.")
            return
        }
        didRequestStart = true
        guard pictureInPicture.isPictureInPicturePossible else {
            didRequestStart = false
            onStatus?("Picture-in-Picture is preparing. Try again in a moment.")
            return
        }
        startIfRequested()
    }

    func stop() {
        guard !stopped else { return }
        stopped = true
        didRequestStart = false
        possibleObservation?.invalidate()
        possibleObservation = nil
        frameTimer?.invalidate()
        frameTimer = nil
        if pictureInPicture?.isPictureInPictureActive == true {
            pictureInPicture?.stopPictureInPicture()
        }
        pictureInPicture?.delegate = nil
        pictureInPicture = nil
        displayLayer.flushAndRemoveImage()
        try? AVAudioSession.sharedInstance().setActive(
            false, options: [.notifyOthersOnDeactivation])
        formatDescription = nil
        controlTimebase = nil
    }

    private func startIfRequested() {
        guard didRequestStart, !stopped,
            let pictureInPicture,
            pictureInPicture.isPictureInPicturePossible,
            !pictureInPicture.isPictureInPictureActive
        else { return }
        didRequestStart = false
        pictureInPicture.startPictureInPicture()
    }

    private func enqueueFrame() {
        guard !stopped, let timebase = controlTimebase else { return }
        if displayLayer.status == .failed {
            displayLayer.flush()
        }
        let renderer = UIGraphicsImageRenderer(
            size: CGSize(width: Self.width, height: Self.height))
        let image = renderer.image { context in
            let bounds = CGRect(x: 0, y: 0, width: Self.width, height: Self.height)
            UIColor.systemBackground.setFill()
            context.fill(bounds)

            let card = bounds.insetBy(dx: 28, dy: 24)
            let path = UIBezierPath(roundedRect: card, cornerRadius: 28)
            UIColor.secondarySystemBackground.setFill()
            path.fill()

            let eyebrow = NSAttributedString(
                string: "KAGISTORE  •  REMOTE PAIRING",
                attributes: [
                    .font: UIFont.systemFont(ofSize: 18, weight: .semibold),
                    .foregroundColor: UIColor.secondaryLabel,
                    .kern: 1.1,
                ])
            eyebrow.draw(in: CGRect(x: 64, y: 58, width: 512, height: 28))

            let heading = NSAttributedString(
                string: title,
                attributes: [
                    .font: UIFont.systemFont(ofSize: 30, weight: .semibold),
                    .foregroundColor: UIColor.label,
                ])
            heading.draw(in: CGRect(x: 64, y: 104, width: 512, height: 42))

            if let code, !code.isEmpty {
                let codeText = NSAttributedString(
                    string: code,
                    attributes: [
                        .font: UIFont.monospacedDigitSystemFont(ofSize: 66, weight: .bold),
                        .foregroundColor: UIColor.label,
                        .kern: 5,
                    ])
                codeText.draw(in: CGRect(x: 64, y: 158, width: 512, height: 82))
            } else {
                let waiting = NSAttributedString(
                    string: "Waiting for Settings…",
                    attributes: [
                        .font: UIFont.systemFont(ofSize: 34, weight: .medium),
                        .foregroundColor: UIColor.label,
                    ])
                waiting.draw(in: CGRect(x: 64, y: 172, width: 512, height: 52))
            }

            let footer = NSAttributedString(
                string: detail,
                attributes: [
                    .font: UIFont.systemFont(ofSize: 17, weight: .regular),
                    .foregroundColor: UIColor.secondaryLabel,
                ])
            footer.draw(in: CGRect(x: 64, y: 274, width: 512, height: 48))
        }

        guard let cgImage = image.cgImage else { return }
        let attributes: [CFString: Any] = [
            kCVPixelBufferCGImageCompatibilityKey: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [:],
        ]
        var pixelBuffer: CVPixelBuffer?
        guard
            CVPixelBufferCreate(
                kCFAllocatorDefault,
                Self.width,
                Self.height,
                kCVPixelFormatType_32BGRA,
                attributes as CFDictionary,
                &pixelBuffer) == kCVReturnSuccess,
            let pixelBuffer
        else { return }

        guard CVPixelBufferLockBaseAddress(pixelBuffer, []) == kCVReturnSuccess else { return }
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }
        guard let baseAddress = CVPixelBufferGetBaseAddress(pixelBuffer),
            let bitmap = CGContext(
                data: baseAddress,
                width: Self.width,
                height: Self.height,
                bitsPerComponent: 8,
                bytesPerRow: CVPixelBufferGetBytesPerRow(pixelBuffer),
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue
                    | CGImageAlphaInfo.premultipliedFirst.rawValue)
        else { return }
        bitmap.draw(cgImage, in: CGRect(x: 0, y: 0, width: Self.width, height: Self.height))

        if formatDescription == nil {
            guard
                CMVideoFormatDescriptionCreateForImageBuffer(
                    allocator: kCFAllocatorDefault,
                    imageBuffer: pixelBuffer,
                    formatDescriptionOut: &formatDescription) == noErr
            else { return }
        }
        guard let formatDescription else { return }
        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: 1),
            presentationTimeStamp: CMTimebaseGetTime(timebase),
            decodeTimeStamp: .invalid)
        var sampleBuffer: CMSampleBuffer?
        guard
            CMSampleBufferCreateReadyWithImageBuffer(
                allocator: kCFAllocatorDefault,
                imageBuffer: pixelBuffer,
                formatDescription: formatDescription,
                sampleTiming: &timing,
                sampleBufferOut: &sampleBuffer) == noErr,
            let sampleBuffer
        else { return }
        CMSetAttachment(
            sampleBuffer,
            key: kCMSampleAttachmentKey_DisplayImmediately,
            value: kCFBooleanTrue,
            attachmentMode: kCMAttachmentMode_ShouldPropagate)
        displayLayer.enqueue(sampleBuffer)
    }

    // MARK: - AVPictureInPictureControllerDelegate

    func pictureInPictureControllerDidStartPictureInPicture(
        _ pictureInPictureController: AVPictureInPictureController
    ) {
        onStatus?("Picture-in-Picture is active. Continue the pairing steps in Settings.")
    }

    func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        failedToStartPictureInPictureWithError error: Error
    ) {
        didRequestStart = false
        onStatus?("Picture-in-Picture could not start: " + error.localizedDescription)
    }

    func pictureInPictureControllerDidStopPictureInPicture(
        _ pictureInPictureController: AVPictureInPictureController
    ) {
        didRequestStart = false
        onStatus?("Picture-in-Picture closed.")
    }

    // MARK: - AVPictureInPictureSampleBufferPlaybackDelegate

    func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        setPlaying playing: Bool
    ) {}

    func pictureInPictureControllerTimeRangeForPlayback(
        _ pictureInPictureController: AVPictureInPictureController
    ) -> CMTimeRange {
        CMTimeRange(start: .zero, duration: .positiveInfinity)
    }

    func pictureInPictureControllerIsPlaybackPaused(
        _ pictureInPictureController: AVPictureInPictureController
    ) -> Bool {
        false
    }

    func pictureInPictureControllerShouldProhibitBackgroundAudioPlayback(
        _ pictureInPictureController: AVPictureInPictureController
    ) -> Bool {
        false
    }

    func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        didTransitionToRenderSize newRenderSize: CMVideoDimensions
    ) {}

    func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        skipByInterval interval: CMTime,
        completionHandler: @escaping () -> Void
    ) {
        completionHandler()
    }
}
