// Copyright (c) KagiStore. All rights reserved.

import SwiftUI

/// Compact Library totals above the filter and app list.
struct LibraryOverviewCard: View {
    let appCount: Int
    let signedCount: Int
    let importedCount: Int

    var body: some View {
        Section {
            HStack(spacing: 8) {
                metric("All", count: appCount, symbol: "square.stack")
                Spacer(minLength: 4)
                metric("Signed", count: signedCount, symbol: "signature")
                Spacer(minLength: 4)
                metric("Imported", count: importedCount, symbol: "square.and.arrow.down")
            }
            .padding(12)
            .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .listRowBackground(Color.clear)
        }
    }

    private func metric(_ title: String, count: Int, symbol: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(title, systemImage: symbol)
                .font(.caption2.weight(.medium))
                .foregroundStyle(.secondary)
            Text("\(count)")
                .font(.title3.bold().monospacedDigit())
                .contentTransition(.numericText())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
