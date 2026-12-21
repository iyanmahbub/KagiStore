//
//  ImportView.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI

/// Import destination. Content lands with its subsystem; the screen
/// exists so navigation and deep links have a real target today.
struct ImportView: View {
    var body: some View {
        ContentUnavailableView("Import", systemImage: "square.and.arrow.down")
            .navigationTitle("Import")
    }
}
