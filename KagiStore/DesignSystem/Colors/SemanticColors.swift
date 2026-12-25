//
//  SemanticColors.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI

/// Intent-named colors so views never hard-code raw values.
extension Color {
    /// Compatibility aliases for older call sites. Theme owns the actual
    /// semantic status palette so new UI should prefer `Theme.success`, etc.
    static var success: Color { Theme.success }
    static var warning: Color { Theme.warning }
    static var danger: Color { Theme.danger }
    static let secondaryText = Color.secondary
}
