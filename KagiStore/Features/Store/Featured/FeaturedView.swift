//
//  FeaturedView.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI

/// Featured shelf of the Store tab. Rows arrive with the catalog feed
/// work; the empty state keeps the tab honest until then.
struct FeaturedView: View {
    var body: some View {
        ContentUnavailableView("Featured", systemImage: "star")
    }
}
