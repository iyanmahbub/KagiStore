//
//  QRCodeImage.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
import UIKit
import CoreImage

/// A square, scannable rendering of a short string — used for install
/// links a second device can open without a cable.
struct QRCodeImage: View {
    let text: String
    var side: CGFloat = 160

    var body: some View {
        Group {
            if let image = Self.image(for: text) {
                Image(uiImage: image)
                    .interpolation(.none)
                    .resizable()
                    .scaledToFit()
            } else {
                // A link that cannot be encoded still deserves its slot;
                // the textual form next to it carries the information.
                Color.clear
            }
        }
        .frame(width: side, height: side)
        .accessibilityLabel("QR code for the link")
    }

    /// Renders `text` as a QR bitmap sized for the requested pixel
    /// dimension, with the quiet zone the spec requires.
    static func image(for text: String, pixels: Int = 512) -> UIImage? {
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(text.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage, output.extent.width > 0 else {
            return nil
        }
        let scale = CGFloat(pixels) / output.extent.width
        let scaled = output.transformed(
            by: CGAffineTransform(
                scaleX: scale,
                y: scale))
        let context = CIContext()
        guard let cgImage = context.createCGImage(scaled, from: scaled.extent) else {
            return nil
        }
        return UIImage(cgImage: cgImage)
    }
}
