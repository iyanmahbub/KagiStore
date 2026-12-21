//
//  OnDeviceView.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI

/// On-Device destination. Content lands with its subsystem; the screen
/// exists so navigation and deep links have a real target today.
struct OnDeviceView: View {
    var body: some View {
        ContentUnavailableView("On-Device", systemImage: "iphone")
            .navigationTitle("On-Device")
    }
}
