// Copyright (c) KagiStore. All rights reserved.

import Foundation
import Storage
import SwiftUI
import UIKit

/// A lightweight ring that keeps progress visually attached to the app being signed.
/// The percentage is intentionally spoken/rendered by the subtitle, never stamped on the ring.
struct AppIconProgressRing: View {
    let iconData: Data?
    let fallbackTitle: String
    let accent: Color
    let progress: Double?
    var size: CGFloat = 58
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Circle().stroke(.white.opacity(0.14), lineWidth: max(2, size * 0.055))
            if let progress {
                Circle()
                    .trim(from: 0, to: min(max(progress, 0), 1))
                    .stroke(accent, style: StrokeStyle(lineWidth: max(2, size * 0.055), lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: progress)
            } else {
                Circle().stroke(accent.opacity(0.85), lineWidth: max(2, size * 0.055))
            }
            Group {
                if let iconData, let image = UIImage(data: iconData) {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    ZStack {
                        RoundedRectangle(cornerRadius: size * 0.24, style: .continuous).fill(accent.gradient)
                        Text(String(fallbackTitle.prefix(1)).uppercased())
                            .font(.system(size: size * 0.42, weight: .bold, design: .rounded))
                            .foregroundStyle(SigningContrast.foreground(on: accent))
                    }
                }
            }
            .frame(width: size * 0.76, height: size * 0.76)
            .clipShape(RoundedRectangle(cornerRadius: size * 0.24, style: .continuous))
        }
        .frame(width: size, height: size)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("App icon with signing progress")
    }
}

/// Extracts a representative icon hue and clamps its luminance for dark-glass contrast.
@MainActor
enum SigningIconAccent {
    static func color(from data: Data?) -> Color {
        guard let data, let image = UIImage(data: data), let cgImage = image.cgImage else { return AppTheme.accent }
        let width = 1
        let height = 1
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ), let pixelData = context.data?.assumingMemoryBound(to: UInt8.self) else { return AppTheme.accent }
        context.interpolationQuality = .high
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        let sampled = UIColor(
            red: CGFloat(pixelData[0]) / 255,
            green: CGFloat(pixelData[1]) / 255,
            blue: CGFloat(pixelData[2]) / 255,
            alpha: 1
        )
        var hue: CGFloat = 0
        var saturation: CGFloat = 0
        var brightness: CGFloat = 0
        var alpha: CGFloat = 0
        guard sampled.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha) else {
            return AppTheme.accent
        }
        return Color(UIColor(
            hue: hue,
            saturation: min(max(saturation, 0.42), 0.9),
            brightness: min(max(brightness, 0.34), 0.62),
            alpha: 1
        ))
    }
}

@MainActor
private enum SigningProgressStatus: Equatable {
    case pending
    case current
    case completed
    case failed

    var symbol: String {
        switch self {
        case .pending: "circle"
        case .current: "arrow.triangle.2.circlepath.circle.fill"
        case .completed: "checkmark.circle.fill"
        case .failed: "xmark.circle.fill"
        }
    }

    var color: Color {
        switch self {
        case .pending: .secondary
        case .current: AppTheme.accent
        case .completed: .green
        case .failed: .red
        }
    }
}

private struct SigningProgressRow: Identifiable {
    let id: String
    let title: String
    let status: SigningProgressStatus
}

/// Shows the active IPA pipeline stages as emitted by the native signing engine.
@MainActor
struct SigningProgressStagesView: View {
    let logger: DiagnosticLogger
    let startedAt: Date
    var onRetry: (() -> Void)?

    @State private var events: [DiagnosticEvent] = []

    var body: some View {
        Section {
            ForEach(rows) { row in
                Label(row.title, systemImage: row.status.symbol)
                    .foregroundStyle(row.status.color)
                    .font(.subheadline.weight(row.status == .current ? .semibold : .regular))
            }
            if rows.contains(where: { $0.status == .failed }), let onRetry {
                Button("Retry Sign & Install", systemImage: "arrow.clockwise", action: onRetry)
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
            }
        } header: {
            Text("Signing & Install")
        }
        .task(id: startedAt) {
            events = []
            let stream = await logger.stream(replayExisting: true)
            for await event in stream {
                guard !Task.isCancelled else { break }
                guard event.timestamp >= startedAt, event.domain == .library,
                      event.operation == "signing" else { continue }
                events.append(event)
            }
        }
    }

    private var rows: [SigningProgressRow] {
        let stages: [(String, [String])] = [
            ("Preparing IPA", ["archive-validation", "pre-flight-validation"]),
            ("Processing Application", ["bundle-patch-and-injection"]),
            ("Signing", ["extension-signing", "code-signature"]),
            ("Completing", ["archive-repack"])
        ]
        return stages.map { stage in
            makeRow(title: stage.0, operations: stage.1)
        }
    }

    private func makeRow(title: String, operations: [String]) -> SigningProgressRow {
        let matching = events.filter { event in
            operations.contains { event.stage.hasPrefix($0 + ".") }
        }
        if let latest = matching.last {
            let status: SigningProgressStatus
            if latest.stage.hasSuffix(".failed") || latest.severity == .error {
                status = .failed
            } else if latest.stage.hasSuffix(".completed") {
                status = .completed
            } else {
                status = .current
            }
            return SigningProgressRow(id: title, title: title, status: status)
        }
        return SigningProgressRow(id: title, title: title, status: .pending)
    }
}
