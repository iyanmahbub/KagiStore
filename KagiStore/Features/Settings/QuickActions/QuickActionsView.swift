//
//  QuickActionsView.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI

/// One-tap routes out of Settings into the tasks people come here
/// for most: bringing a package in, choosing how it gets signed, and
/// installing without a computer.
struct QuickActionsView: View {
    var body: some View {
        NavigationLink("Import a package", destination: AnyView(ImportView()))
        NavigationLink("Signing Mode", destination: AnyView(SigningModeView()))
        NavigationLink("On-device install", destination: AnyView(OnDeviceView()))
    }
}
