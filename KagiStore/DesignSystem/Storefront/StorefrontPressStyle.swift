// Copyright (c) KagiStore. All rights reserved.

import SwiftUI

/// A restrained press response for editorial and hero actions.
struct StorefrontPressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.appReduceMotionEnabled) private var appReduceMotion

    private var reduceMotion: Bool { systemReduceMotion || appReduceMotion }

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
            .animation(
                reduceMotion ? nil : .spring(response: 0.32, dampingFraction: 0.82),
                value: configuration.isPressed
            )
    }
}
