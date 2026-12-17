// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreNetwork
import Storage
import SwiftUI

struct StorefrontProductFacts: View {
    let package: AppPackage
    let sourceCount: Int

    private var facts: [(String, String)] {
        var values = [("Version", package.version), ("Sources", "\(sourceCount)")]
        if let bytes = package.fileSizeBytes {
            values.append(("Size", ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)))
        }
        if let minimumOSVersion = package.minimumOSVersion {
            values.append(("Minimum iOS", minimumOSVersion))
        }
        return values
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 10) { factCells }
            VStack(alignment: .leading, spacing: 12) { factCells }
        }
        .padding(14)
        .background(StorefrontStyle.surface())
    }

    @ViewBuilder
    private var factCells: some View {
        ForEach(Array(facts.enumerated()), id: \.offset) { element in
            VStack(alignment: .leading, spacing: 5) {
                Text(element.element.0.uppercased())
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(element.element.1)
                    .font(.system(.subheadline, design: .rounded).weight(.semibold).monospacedDigit())
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
