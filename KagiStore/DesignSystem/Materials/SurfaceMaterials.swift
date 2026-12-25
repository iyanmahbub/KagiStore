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
    /// Navigation and bottom-action surface. Uses iOS 17 materials;
    /// Liquid Glass is applied by the shared StoreRootBar where supported.
    static let bar = Material.ultraThin
}

private struct AdaptiveMaterialBackground: ViewModifier {
    let material: Material

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @ViewBuilder
    func body(content: Content) -> some View {
        if reduceTransparency {
            content.background(Theme.cardBackground)
        } else {
            content.background(material)
        }
    }
}

extension View {
    /// Applies the restrained glass treatment to the navigation bar
    /// of the stack the view sits in.
    func navBarGlass() -> some View {
        toolbarBackground(SurfaceMaterials.bar, for: .navigationBar)
            .toolbar(.visible, for: .navigationBar)
    }

    /// Applies a shared translucent surface, replacing it with a solid
    /// theme card when the user requests reduced transparency.
    func adaptiveMaterialBackground(_ material: Material = SurfaceMaterials.bar) -> some View {
        modifier(AdaptiveMaterialBackground(material: material))
    }
}
