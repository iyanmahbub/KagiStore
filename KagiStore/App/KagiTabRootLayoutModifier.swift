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
            .contentMargins(.horizontal, 16, for: .scrollContent)
            .contentMargins(.top, 8, for: .scrollContent)
            .listSectionSpacing(20)
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if tab == .discover {
                        Button {
                            if !container.tabs.visibleTabs.contains(.updates) {
                                container.tabs.setVisible(true, for: .updates)
                            }
                            container.tabs.select(.updates)
                        } label: {
                            Label("Updates", systemImage: AppTab.updates.symbol)
                                .labelStyle(.iconOnly)
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .foregroundStyle(.primary)
                        .accessibilityLabel("Updates")
                        .accessibilityHint("Opens available app updates")
                    }

                    if [.home, .games, .discover, .library].contains(tab) {
                        ProfileAvatarButton {
                            container.tabs.accountPresented = true
                        }
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                        .accessibilityIdentifier("profile-avatar")
                    }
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
