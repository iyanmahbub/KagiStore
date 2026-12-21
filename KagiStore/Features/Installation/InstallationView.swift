//
//  InstallationView.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI

/// Installation destination. Content lands with its subsystem; the screen
/// exists so navigation and deep links have a real target today.
struct InstallationView: View {
    var body: some View {
        ContentUnavailableView("Installation", systemImage: "icloud.and.arrow.down")
    }
}
