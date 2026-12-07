#if DEBUG || STAGING
import SwiftUI

/// Debug-only diagnostic menu entry point.
public struct DebugMenuView: View {
    public init() {}

    public var body: some View {
        EmptyView()
    }
}
#endif
