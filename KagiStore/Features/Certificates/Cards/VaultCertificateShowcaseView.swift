// Copyright (c) KagiStore. All rights reserved.

import SwiftUI
import UIKit
import Foundation

struct VaultCertificateDisplayItem: Identifiable, Sendable, Equatable {
    enum Kind: Sendable, Equatable {
        case certificate
        case appleID
    }

    let id: String
    let kind: Kind
    let title: String
    let certificateName: String
    let isSelected: Bool
    let isActiveSigningCertificate: Bool
    let statusWord: String
    let daysRemaining: Int
    let expiryDate: Date?
    let team: String
    let issuer: String
    let devices: String
    let ocsp: String
    let entitlements: String
    let tags: [String]
    let canRevokeCertificate: Bool
}

struct VaultCertificateShowcaseSection: View {
    let items: [VaultCertificateDisplayItem]
    let onImportPKCS12: () -> Void
    let onAddAppleID: () -> Void
    let onSelectItem: (VaultCertificateDisplayItem) -> Void
    let onManageAccount: (VaultCertificateDisplayItem) -> Void
    let onRefreshItem: (VaultCertificateDisplayItem) -> Void
    let onDeleteItem: (VaultCertificateDisplayItem) -> Void
    let onRevokeCertificate: (VaultCertificateDisplayItem) -> Void

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @State private var expandedIDs: Set<String> = []
    @State private var copiedLabel: String?
    @State private var copyTrigger = 0

    private var activeIdentityAccessibilityLabel: String {
        let activeTitle = items.first(where: \.isSelected)?.title ?? String(localized: "none")
        return String(localized: "\(items.count) identities. Active: \(activeTitle)")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                entryTile(
                    title: "Import .p12",
                    subtitle: "Certificate + profile",
                    symbol: "person.text.rectangle",
                    action: onImportPKCS12
                )
                entryTile(
                    title: "Apple ID",
                    subtitle: "Free or paid account",
                    symbol: "person.badge.key",
                    action: onAddAppleID
                )
            }

            if items.isEmpty {
                Text("No signing identities are saved yet.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(15)
                    .background(
                        Color(uiColor: .secondarySystemBackground),
                        in: RoundedRectangle(cornerRadius: 22, style: .continuous)
                    )
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("SIGNING IDENTITIES")
                            .font(.caption2.weight(.bold))
                            .tracking(1.2)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("\(items.count) in vault")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.tertiary)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(activeIdentityAccessibilityLabel))
                    ForEach(items) { item in
                        identityCard(item)
                    }
                }
            }
        }
        .sensoryFeedback(.impact(weight: .light), trigger: copyTrigger)
        .task(id: copyTrigger) {
            guard copyTrigger > 0 else { return }
            let activeTrigger = copyTrigger
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, activeTrigger == copyTrigger else { return }
            copiedLabel = nil
        }
    }

    private func entryTile(
        title: LocalizedStringKey,
        subtitle: LocalizedStringKey,
        symbol: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 9) {
                Image(systemName: symbol)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(AppTheme.accent)
                Spacer(minLength: 0)
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.82)
                Text(subtitle)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity, minHeight: 82, alignment: .leading)
            .padding(13)
            .background {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(reduceTransparency || colorSchemeContrast == .increased
                          ? Color(uiColor: .secondarySystemBackground)
                          : Color(uiColor: .secondarySystemBackground).opacity(0.72))
            }
            .overlay {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: [.white.opacity(0.22), .white.opacity(0.04)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 1
                    )
            }
            .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
    }

    private func identityCard(_ item: VaultCertificateDisplayItem) -> some View {
        let isExpanded = expandedIDs.contains(item.id)
        let statusWord = item.statusWord
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)

        return VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 8) {
                Button {
                    onSelectItem(item)
                } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Text(item.certificateName)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if item.isSelected {
                    Text("Selected")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(AppTheme.accent.opacity(0.14), in: Capsule())
                }
                Button {
                    withAnimation(reduceMotion ? nil : .snappy(duration: 0.22)) {
                        if isExpanded {
                            expandedIDs.remove(item.id)
                        } else {
                            expandedIDs.insert(item.id)
                        }
                    }
                } label: {
                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 32, height: 32)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isExpanded ? "Collapse identity details" : "Expand identity details")
            }

            HStack(spacing: 7) {
                Circle()
                    .fill(statusColor(for: item.statusWord))
                    .frame(width: 8, height: 8)
                    .accessibilityHidden(true)
                Text("\(statusWord) · \(max(0, item.daysRemaining)) days left")
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(statusColor(for: item.statusWord))
                    .contentTransition(.numericText())
                Spacer(minLength: 4)
                if let expiryDate = item.expiryDate {
                    Text("Expires \(expiryDate, format: .dateTime.month(.abbreviated).day().year())")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } else {
                    Text("Expiry unavailable")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(item.tags, id: \.self) { tag in
                        Text(tag)
                            .font(.caption2.weight(.medium))
                            .lineLimit(1)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(Color.primary.opacity(0.07), in: Capsule())
                    }
                }
            }

            if isExpanded {
                VStack(spacing: 7) {
                    copyableRow("Team", copyLabel: String(localized: "Team"), value: item.team)
                    copyableRow("Issuer", copyLabel: String(localized: "Issuer"), value: item.issuer)
                    copyableRow("Devices", copyLabel: String(localized: "Devices"), value: item.devices)
                    copyableRow("OCSP", copyLabel: String(localized: "OCSP"), value: item.ocsp)
                    copyableRow("Entitlements", copyLabel: String(localized: "Entitlements"), value: item.entitlements)
                    if copiedLabel != nil {
                        Label("Copied to clipboard", systemImage: "checkmark.circle.fill")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.green)
                            .transition(.opacity)
                            .accessibilityLabel("Copied to clipboard")
                    }
                    HStack(spacing: 8) {
                        Button(action: { onManageAccount(item) }) {
                            Label(
                                item.kind == .certificate ? "View Certificate" : "Manage Account",
                                systemImage: item.kind == .certificate
                                    ? "doc.text.magnifyingglass"
                                    : "person.crop.circle"
                            )
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        Button(action: { onRefreshItem(item) }) {
                            Image(systemName: "arrow.clockwise")
                                .frame(width: 38, height: 34)
                        }
                        .buttonStyle(.bordered)
                        .accessibilityLabel("Refresh")
                        Button(role: .destructive, action: { onDeleteItem(item) }) {
                            Image(systemName: "trash")
                                .frame(width: 38, height: 34)
                        }
                        .buttonStyle(.bordered)
                        .accessibilityLabel(item.kind == .certificate ? "Delete certificate" : "Sign out")
                    }
                    if item.canRevokeCertificate {
                        Button(role: .destructive) {
                            onRevokeCertificate(item)
                        } label: {
                            Label("Revoke Certificate", systemImage: "xmark.shield.fill")
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(.bordered)
                    }
                }
                .padding(.top, 2)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(14)
        .background {
            if reduceTransparency || colorSchemeContrast == .increased {
                shape.fill(Color(uiColor: .secondarySystemBackground))
            } else {
                shape.fill(.ultraThickMaterial)
            }
        }
        .overlay {
            shape.strokeBorder(
                LinearGradient(
                    colors: [.white.opacity(0.22), .white.opacity(0.04)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                lineWidth: 1
            )
        }
        .contentShape(shape)
        .accessibilityIdentifier("vault.identity.\(item.id)")
        .accessibilityAction(named: Text("Show identity details")) {
            withAnimation(reduceMotion ? nil : .snappy(duration: 0.22)) {
                if expandedIDs.contains(item.id) {
                    expandedIDs.remove(item.id)
                } else {
                    expandedIDs.insert(item.id)
                }
            }
        }
    }

    private func statusColor(for statusWord: String) -> Color {
        if statusWord == String(localized: "Revoked") {
            return Color(red: 255.0 / 255.0, green: 69.0 / 255.0, blue: 58.0 / 255.0)
        }
        if statusWord == String(localized: "Warning") {
            return Color(red: 255.0 / 255.0, green: 214.0 / 255.0, blue: 10.0 / 255.0)
        }
        return Color(red: 48.0 / 255.0, green: 209.0 / 255.0, blue: 88.0 / 255.0)
    }

    private func copyableRow(
        _ label: LocalizedStringKey,
        copyLabel: String,
        value: String
    ) -> some View {
        LabeledContent(label) {
            Button {
                UIPasteboard.general.string = value
                copiedLabel = copyLabel
                copyTrigger += 1
            } label: {
                HStack(spacing: 5) {
                    Text(value)
                        .font(.caption2.monospaced())
                        .multilineTextAlignment(.trailing)
                        .lineLimit(1)
                    Image(systemName: "doc.on.doc")
                        .font(.caption2)
                        .foregroundStyle(AppTheme.accent)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Copy \(copyLabel)"))
        }
    }
}
