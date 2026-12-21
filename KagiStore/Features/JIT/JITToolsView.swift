//
//  JITToolsView.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI

/// JIT destination. Content lands with its subsystem; the screen
/// exists so navigation and deep links have a real target today.
struct JITToolsView: View {
    var body: some View {
        ContentUnavailableView("JIT", systemImage: "bolt")
    }
}
