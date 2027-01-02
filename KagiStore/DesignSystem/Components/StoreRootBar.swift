//
//  StoreRootBar.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI

/// Consistent root header for the five primary tabs: the tab's corner action on
/// the left, the App Store's large title, the tab's own controls, and the
/// Profile Hub avatar on the right.
///
/// Both slots are supplied by the screen, because they differ: the storefront
/// tabs put Add Source in the corner, the Library puts its universal importer
/// there, and each tab keeps its own refresh or download controls. What is shared
/// is the layout, the spacing and the condensing behaviour, so five tabs read as
/// one design.
struct StoreRootBar<Leading: View, Trailing: View>: View {
    let title: String
    let condenseProgress: CGFloat
    let leading: Leading
    let trailing: Trailing

    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var internalSourceSheetPresented = false
    private let sourceSheetPresented: Binding<Bool>?

    private var isShowingSources: Binding<Bool> {
        sourceSheetPresented ?? $internalSourceSheetPresented
    }

    init(
        title: String,
        condenseProgress: CGFloat = 0,
        sourceSheetPresented: Binding<Bool>? = nil,
        @ViewBuilder leading: () -> Leading,
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.title = title
        self.condenseProgress = condenseProgress
        self.sourceSheetPresented = sourceSheetPresented
        self.leading = leading()
        self.trailing = trailing()
    }

    var body: some View {
        StoreTabHeader(
            title: title,
            condenseProgress: condenseProgress
        ) {
            leading
        } trailing: {
            trailing
        }
        .sheet(isPresented: isShowingSources) {
            SourcesView()
                .kagiEnvironment()
                .frame(maxWidth: sizeClass == .regular ? 560 : .infinity)
        }
    }
}

extension StoreRootBar where Leading == EmptyView {
    /// A header with no corner action.
    init(
        title: String,
        condenseProgress: CGFloat = 0,
        sourceSheetPresented: Binding<Bool>? = nil,
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.init(
            title: title,
            condenseProgress: condenseProgress,
            sourceSheetPresented: sourceSheetPresented,
            leading: { EmptyView() },
            trailing: trailing)
    }
}

extension StoreRootBar where Trailing == EmptyView {
    /// A header whose only control is the avatar.
    init(
        title: String,
        condenseProgress: CGFloat = 0,
        @ViewBuilder leading: () -> Leading
    ) {
        self.init(
            title: title,
            condenseProgress: condenseProgress,
            sourceSheetPresented: nil,
            leading: leading,
            trailing: { EmptyView() })
    }
}
