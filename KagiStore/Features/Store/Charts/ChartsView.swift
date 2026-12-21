//
//  ChartsView.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI

/// Charts shelf of the Store tab. Rows arrive with the catalog feed
/// work; the empty state keeps the tab honest until then.
struct ChartsView: View {
    var body: some View {
        ContentUnavailableView("Charts", systemImage: "chart.bar")
    }
}
