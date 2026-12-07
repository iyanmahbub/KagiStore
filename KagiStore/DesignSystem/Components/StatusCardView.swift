// Copyright (c) KagiStore. All rights reserved.

import SwiftUI

/// Compact adaptive status presentation.
public struct StatusCardView: View {
    public let title: String
    public let detail: String

    public init(title: String, detail: String = "") {
        self.title = title
        self.detail = detail
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.headline)
            if !detail.isEmpty { Text(detail).font(.subheadline).foregroundStyle(.secondary) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: 16))
    }
}
