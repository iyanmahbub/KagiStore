// Copyright (c) KagiStore. All rights reserved.

import SwiftUI
import UIKit

struct SettingsWorkflowBadge: View {
    let symbol: String
    let tint: Color

    @Environment(\.accessibilityContrast) private var accessibilityContrast

    private var foreground: Color {
        let color = UIColor(tint)
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        guard color.getRed(&red, green: &green, blue: &blue, alpha: nil) else { return .white }
        func linear(_ value: CGFloat) -> CGFloat {
            value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        let luminance = 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
        return luminance > 0.18 ? .black : .white
    }

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(foreground)
            .frame(width: 34, height: 34)
            .background(tint.gradient, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.primary.opacity(accessibilityContrast == .increased ? 0.8 : 0.14), lineWidth: accessibilityContrast == .increased ? 1.5 : 0.75)
            }
            .accessibilityHidden(true)
    }
}

struct SettingsWorkflowCard<Content: View>: View {
    let isHighlighted: Bool
    @ViewBuilder let content: Content

    init(isHighlighted: Bool = false, @ViewBuilder content: () -> Content) {
        self.isHighlighted = isHighlighted
        self.content = content()
    }

    var body: some View {
        VStack(spacing: 0) {
            content
        }
        .modifier(CrystalSurface(cornerRadius: 17))
        .overlay {
            RoundedRectangle(cornerRadius: 17, style: .continuous)
                .strokeBorder(
                    isHighlighted ? AppTheme.accent.opacity(0.85) : Color.primary.opacity(0.12),
                    lineWidth: isHighlighted ? 2 : 1
                )
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .contain)
    }
}

struct SettingsWorkflowRow<Destination: View>: View {
    let title: String
    let detail: String?
    let symbol: String
    let tint: Color
    @ViewBuilder let destination: Destination

    init(
        _ title: String,
        detail: String? = nil,
        symbol: String,
        tint: Color,
        @ViewBuilder destination: () -> Destination
    ) {
        self.title = title
        self.detail = detail
        self.symbol = symbol
        self.tint = tint
        self.destination = destination()
    }

    var body: some View {
        NavigationLink { destination } label: {
            HStack(spacing: 11) {
                SettingsWorkflowBadge(symbol: symbol, tint: tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                    if let detail {
                        Text(detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .frame(minHeight: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .accessibilityIdentifier("settings.navigationRow.\(title)")
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
    }
}

struct SettingsWorkflowToggleRow: View {
    let title: String
    let detail: String?
    let symbol: String
    let tint: Color
    @Binding var isOn: Bool

    var body: some View {
        HStack(spacing: 11) {
            SettingsWorkflowBadge(symbol: symbol, tint: tint)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                if let detail {
                    Text(detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 4)
            Toggle(title, isOn: $isOn).labelsHidden().tint(AppTheme.accent)
                .accessibilityLabel(title)
        }
        .frame(minHeight: 50)
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .contentShape(Rectangle())
    }
}

struct SettingsWorkflowCapsulePicker: View {
    let title: String
    let options: [SettingsWorkflowChoice]
    @Binding var selection: String
    @Namespace private var selectionNamespace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
            HStack(spacing: 3) {
                ForEach(options) { option in
                    Button {
                        UISelectionFeedbackGenerator().selectionChanged()
                        if reduceMotion {
                            selection = option.value
                        } else {
                            withAnimation(.snappy(duration: 0.22, extraBounce: 0.03)) {
                                selection = option.value
                            }
                        }
                    } label: {
                        Text(option.title)
                            .font(.caption.weight(selection == option.value ? .semibold : .medium))
                            .foregroundStyle(selection == option.value ? Color.primary : Color.secondary)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 8)
                            .frame(maxWidth: .infinity)
                            .background {
                                if selection == option.value {
                                    Capsule().fill(.regularMaterial)
                                        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.12), lineWidth: 1))
                                        .matchedGeometryEffect(id: "settings-choice-highlight", in: selectionNamespace)
                                }
                            }
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selection == option.value ? .isSelected : [])
                }
            }
            .padding(3)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(Color.primary.opacity(0.12), lineWidth: 1))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }
}

struct SettingsWorkflowChoice: Identifiable, Hashable {
    let title: String
    let value: String
    var id: String { value }
}

struct SettingsWorkflowPastePermissionRow: View {
    var body: some View {
        HStack(alignment: .top, spacing: 11) {
            SettingsWorkflowBadge(symbol: "hand.raised.fill", tint: .orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("Pasteboard Permission")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                Text(
                    "If iOS asks to paste from another app, allow access to use URL suggestions. "
                        + "You can review paste access in this app’s iOS Settings."
                )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
        }
        .frame(minHeight: 48, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .accessibilityElement(children: .combine)
    }
}

struct SettingsWorkflowButtonRow: View {
    let title: String
    let detail: String?
    let symbol: String
    let tint: Color
    let isDisabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 11) {
                SettingsWorkflowBadge(symbol: symbol, tint: tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                    if let detail {
                        Text(detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 4)
                Image(systemName: "arrow.right.circle.fill")
                    .font(.title3)
                    .foregroundStyle(tint)
                    .accessibilityHidden(true)
            }
            .frame(minHeight: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
    }
}

struct SettingsWorkflowInfoRow: View {
    let title: String
    let value: String
    let symbol: String
    let tint: Color

    var body: some View {
        ViewThatFits(in: .horizontal) {
            horizontalLayout
            verticalLayout
        }
        .frame(minHeight: 48)
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("settings.infoRow.\(title)")
    }

    private var horizontalLayout: some View {
        HStack(spacing: 11) {
            SettingsWorkflowBadge(symbol: symbol, tint: tint)
            Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(2)
            Spacer(minLength: 4)
            Text(value).font(.caption.weight(.medium)).foregroundStyle(.secondary)
                .multilineTextAlignment(.trailing)
                .monospacedDigit()
                .lineLimit(2)
        }
        .frame(minHeight: 48)
    }

    private var verticalLayout: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 9) {
                SettingsWorkflowBadge(symbol: symbol, tint: tint)
                Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
            }
            Text(value).font(.caption.weight(.medium)).foregroundStyle(.secondary)
                .monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, 43)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct SettingsRowSeparator: View {
    var body: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.08))
            .frame(height: 1 / UIScreen.main.scale)
            .padding(.leading, 57)
            .accessibilityHidden(true)
    }
}

struct SettingsJumpPulse: ViewModifier {
    let isActive: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var highlighted = false

    func body(content: Content) -> some View {
        content
            .overlay {
                RoundedRectangle(cornerRadius: 17, style: .continuous)
                    .strokeBorder(AppTheme.accent.opacity(highlighted ? 0.9 : 0), lineWidth: 2)
                    .allowsHitTesting(false)
            }
            .onChange(of: isActive) { _, active in
                guard active else { return }
                if reduceMotion {
                    highlighted = true
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(1_200))
                        highlighted = false
                    }
                } else {
                    highlighted = true
                    withAnimation(.easeInOut(duration: 0.24).repeatCount(4, autoreverses: true)) {
                        highlighted = false
                    }
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(1_200))
                        highlighted = false
                    }
                }
            }
    }
}
