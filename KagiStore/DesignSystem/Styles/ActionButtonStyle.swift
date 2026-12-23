//
//  ActionButtonStyle.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI

/// Prominent filled button used for primary row actions.
struct ActionButtonStyle: ButtonStyle {
    var role: Role = .normal

    enum Role {
        case normal, destructive
    }

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(
                role == .destructive ? Color.red : Color.accentColor,
                in: Capsule()
            )
            .foregroundStyle(.white)
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}
