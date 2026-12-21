//
//  ContainersView.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI

/// Containers destination. Content lands with its subsystem; the screen
/// exists so navigation and deep links have a real target today.
struct ContainersView: View {
    var body: some View {
        ContentUnavailableView("Containers", systemImage: "square.3.layers.3d")
    }
}
