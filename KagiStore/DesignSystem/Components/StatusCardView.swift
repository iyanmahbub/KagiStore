import SwiftUI

/// Compact status presentation component.
public struct StatusCardView: View {
    public let title: String

    public init(title: String) {
        self.title = title
    }

    public var body: some View {
        Text(title)
    }
}
