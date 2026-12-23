//
//  SurfaceMaterials.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI

/// Material pairings for cards and sheets.
enum SurfaceMaterials {
    /// Background behind scrolling content.
    static let canvas = Material.regular
    /// Elevated card inside a list or grid.
    static let card = Material.ultraThin
    /// Modal sheet surface.
    static let sheet = Material.thick
    /// Navigation bar surface: restrained glass that lets the
    /// content show through. iOS 17 materials only — no API newer
    /// than the deployment target is referenced anywhere in the
    /// treatment, so nothing needs an `#available` guard.
    static let bar = Material.ultraThin
}

extension View {
    /// Applies the restrained glass treatment to the navigation bar
    /// of the stack the view sits in.
    func navBarGlass() -> some View {
        toolbarBackground(.ultraThinMaterial, for: .navigationBar)
            .toolbar(.visible, for: .navigationBar)
    }
}
