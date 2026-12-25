//
//  StoreRootBar.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI

/// Consistent, low-depth control bar for the five primary tabs. Sources and
/// Profile stay in the same location on every root screen; tab-specific actions
/// are supplied by the caller. iOS 26+ uses Liquid Glass, with an opaque or
/// material fallback for iOS 17 and Reduce Transparency.
struct StoreRootBar<Trailing: View>: View {
    let title: String
    let trailing: Trailing

    @EnvironmentObject private var environment: AppEnvironment
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var internalSourceSheetPresented = false
    private let sourceSheetPresented: Binding<Bool>?

    private var isShowingSources: Binding<Bool> {
        sourceSheetPresented ?? $internalSourceSheetPresented
    }

    init(
        title: String,
        sourceSheetPresented: Binding<Bool>? = nil,
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.title = title
        self.sourceSheetPresented = sourceSheetPresented
        self.trailing = trailing()
    }

    var body: some View {
        HStack(spacing: Theme.Spacing.small) {
            HStack(spacing: 0) {
                sourcesButton
                Spacer(minLength: 0)
            }
            .frame(width: 92)

            Text(LocalizedStringKey(title))
                .font(.title2.weight(.bold))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(maxWidth: .infinity)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("store.root.\(title.lowercased())")

            HStack(spacing: 4) {
                trailing
                    .frame(width: 44, height: 44)
                profileButton
            }
            .frame(width: 92)
        }
        .buttonStyle(.plain)
        .font(.title3)
        .foregroundStyle(Theme.accent)
        .padding(.horizontal, Theme.Spacing.medium)
        .padding(.vertical, Theme.Spacing.xSmall)
        .background(barSurface)
        .padding(.horizontal, Theme.Spacing.cardPadding)
        .padding(.top, Theme.Spacing.small)
        .padding(.bottom, Theme.Spacing.small)
        .sheet(isPresented: isShowingSources) {
            SourcesView()
                .frame(maxWidth: sizeClass == .regular ? 520 : .infinity)
        }
    }

    private var sourcesButton: some View {
        Button {
            isShowingSources.wrappedValue = true
        } label: {
            Image(systemName: "square.stack.3d.up")
                .frame(width: 44, height: 44)
                .contentShape(Circle())
                .background { controlSurface }
        }
        .accessibilityLabel("Sources")
        .accessibilityIdentifier("sources.open")
    }

    private var profileButton: some View {
        Button {
            environment.profileRequest = ProfileSheetRequest(target: .hub)
        } label: {
            Image(systemName: "person.crop.circle.fill")
                .frame(width: 44, height: 44)
                .contentShape(Circle())
                .background { controlSurface }
        }
        .accessibilityLabel("Profile")
        .accessibilityHint("Opens your profile and settings")
        .accessibilityIdentifier("profile.open")
    }

    @ViewBuilder
    private var barSurface: some View {
        if reduceTransparency {
            RoundedRectangle(cornerRadius: Theme.Radius.rail, style: .continuous)
                .fill(Theme.cardBackground)
        } else {
            #if compiler(>=6.2)
            if #available(iOS 26.0, *) {
                RoundedRectangle(cornerRadius: Theme.Radius.rail, style: .continuous)
                    .fill(.clear)
                    .glassEffect(.regular, in: .rect(cornerRadius: Theme.Radius.rail))
            } else {
                RoundedRectangle(cornerRadius: Theme.Radius.rail, style: .continuous)
                    .fill(SurfaceMaterials.bar)
            }
            #else
            RoundedRectangle(cornerRadius: Theme.Radius.rail, style: .continuous)
                .fill(SurfaceMaterials.bar)
            #endif
        }
    }

    @ViewBuilder
    private var controlSurface: some View {
        if reduceTransparency {
            Circle().fill(Theme.cardBackground)
        } else {
            #if compiler(>=6.2)
            if #available(iOS 26.0, *) {
                Circle().fill(.clear).glassEffect(.regular, in: .circle)
            } else {
                Circle().fill(SurfaceMaterials.bar)
            }
            #else
            Circle().fill(SurfaceMaterials.bar)
            #endif
        }
    }
}
