// Copyright (c) KagiStore. All rights reserved.

import CoreImage.CIFilterBuiltins
import SwiftUI
import UIKit

/// Local QR representation of the active transfer address.
struct TransferQRCodeView: View {
    let url: URL

    private var codeImage: UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(url.absoluteString.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)) else {
            return nil
        }
        return UIImage(ciImage: output)
    }

    var body: some View {
        Group {
            if let codeImage {
                Image(uiImage: codeImage)
                    .interpolation(.none)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 168, height: 168)
                    .padding(8)
                    .background(.white, in: RoundedRectangle(cornerRadius: 14))
                    .accessibilityLabel("QR code for transfer address \(url.absoluteString)")
            } else {
                Label("Could not create the transfer QR code.", systemImage: "qrcode")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity)
    }
}
