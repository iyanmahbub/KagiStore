// Copyright (c) KagiStore. All rights reserved.

import UIKit

/// Centralized, independently configurable haptic feedback for native app workflows.
@MainActor
enum AppHaptics {
    private static let legacyKey = "hapticsEnabled"

    static func navigationSelection() {
        guard isEnabled("navigationHapticsEnabled") else { return }
        UISelectionFeedbackGenerator().selectionChanged()
    }

    static func buttonTap() {
        guard isEnabled("buttonHapticsEnabled") else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    static func completion() {
        guard isEnabled("completionHapticsEnabled") else { return }
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }

    static func error() {
        guard isEnabled("errorHapticsEnabled") else { return }
        UINotificationFeedbackGenerator().notificationOccurred(.error)
    }

    private static func isEnabled(_ key: String) -> Bool {
        UserDefaults.standard.object(forKey: key) as? Bool
            ?? UserDefaults.standard.object(forKey: legacyKey) as? Bool
            ?? true
    }
}
