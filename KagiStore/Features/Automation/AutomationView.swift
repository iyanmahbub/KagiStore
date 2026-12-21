//
//  AutomationView.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI

/// Automation destination. Content lands with its subsystem; the screen
/// exists so navigation and deep links have a real target today.
struct AutomationView: View {
    var body: some View {
        ContentUnavailableView("Automation", systemImage: "gearshape")
    }
}
