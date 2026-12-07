// Copyright (c) KagiStore. All rights reserved.

import SwiftUI
#if DEBUG || STAGING
import UIKit

/// Debug-only diagnostic menu entry point.
public struct DebugMenuView: View {
    public init() {}

    public var body: some View {
        NavigationStack {
            Text("Diagnostics are available in development builds.")
                .navigationTitle("Debug")
        }
    }
}

struct ShakeDetector: UIViewControllerRepresentable {
    var onShake: () -> Void

    func makeUIViewController(context: Context) -> ShakeController {
        let controller = ShakeController()
        controller.onShake = onShake
        return controller
    }

    func updateUIViewController(_ controller: ShakeController, context: Context) {
        controller.onShake = onShake
    }
}

final class ShakeController: UIViewController {
    var onShake: (() -> Void)?
    override var canBecomeFirstResponder: Bool { true }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        becomeFirstResponder()
    }

    override func motionEnded(_ motion: UIEvent.EventSubtype, with event: UIEvent?) {
        super.motionEnded(motion, with: event)
        if motion == .motionShake { onShake?() }
    }
}
#endif
