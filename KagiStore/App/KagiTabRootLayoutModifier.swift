// Copyright (c) KagiStore. All rights reserved.

import SwiftUI

/// Shared section-heading typography and minimum vertical rhythm for primary-tab content.
struct KagiTabSectionHeading: View {
    let title: String
    var systemImage: String?

    init(_ title: String, systemImage: String? = nil) {
        self.title = title
        self.systemImage = systemImage
    }

    var body: some View {
        HStack(spacing: 8) {
            if let systemImage {
                Image(systemName: systemImage).accessibilityHidden(true)
            }
            Text(title)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.system(.headline, design: AppTheme.headingDesign).weight(.semibold))
        .foregroundStyle(.primary)
        .frame(minHeight: 36, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// Shared root metrics and trailing account chrome for every primary destination.
struct KagiTabRootLayoutModifier: ViewModifier {
    let tab: AppTab
    let container: AppContainer

    func body(content: Content) -> some View {
        largeTitle(content)
            .contentMargins(.horizontal, [.home, .discover, .library].contains(tab) ? 0 : 16, for: .scrollContent)
            .contentMargins(.top, [.home, .discover, .library].contains(tab) ? 0 : 8, for: .scrollContent)
            .listSectionSpacing(16)
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if [.home, .games, .discover].contains(tab) {
                        Button {
                            container.tabs.sourcesPresented = true
                        } label: {
                            Image(systemName: "plus")
                                .font(.system(size: 16, weight: .semibold))
                                .frame(width: 40, height: 40)
                                .background(.thinMaterial, in: Circle())
                        }
                        .accessibilityLabel("Add or manage sources")
                        .accessibilityIdentifier("storefront.add-source")
                    }
                    ProfileAvatarButton {
                        container.tabs.accountPresented = true
                    }
                    .frame(width: 44, height: 44)
                    .contentShape(Circle())
                    .accessibilityIdentifier("profile-avatar")
                }
            }
    }

    @ViewBuilder
    private func largeTitle(_ content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.toolbarTitleDisplayMode(.large)
        } else {
            content.navigationBarTitleDisplayMode(.large)
        }
    }
}
