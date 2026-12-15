// Copyright (c) KagiStore. All rights reserved.

import Foundation
import Storage
import SwiftUI
import UIKit

struct HomeActiveIdentityCard: View {
    let certificate: StoredCertificate?
    let account: StoredAppleIDAccount?
    let container: AppContainer
    let certificateStatus: String?
    let serviceAccount: StoredAppleIDAccount?
    let onChange: () -> Void

    private var expirationDate: Date? {
        certificate?.expirationDate ?? account?.expirationDate
    }

    private var daysRemaining: Int? {
        guard let expirationDate else { return nil }
        return max(0, Int(ceil(expirationDate.timeIntervalSinceNow / 86_400)))
    }

    private var identityName: String {
        certificate?.name ?? account?.teamName ?? "No signing identity"
    }

    private var identityDetail: String {
        if let certificate {
            return certificate.teamName ?? certificate.teamIdentifier ?? "Developer identity"
        }
        return account?.appleIDEmail ?? "Add a certificate or Apple account to get started"
    }

    private var isRevoked: Bool {
        guard let certificate else { return false }
        if case .revoked = certificate.revocationStatus { return true }
        return false
    }

    private var profileTag: String {
        guard certificate != nil || account != nil else { return "No profile" }
        if certificate?.isAppleIDGenerated == true || account != nil { return "Free ID" }
        if certificate?.distributionKindRaw.localizedCaseInsensitiveContains("wildcard") == true
            || certificate?.name.localizedCaseInsensitiveContains("wildcard") == true
            || certificate?.entitlementsXML?.contains("*") == true {
            return "Wildcard"
        }
        return "Development"
    }

    private var daysProgress: Double {
        guard let daysRemaining else { return 0 }
        return min(max(Double(daysRemaining) / 365, 0), 1)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(certificate != nil
                         ? "ACTIVE CERTIFICATE" : account != nil ? "ACTIVE ACCOUNT" : "SIGNING IDENTITY")
                        .font(.caption2.weight(.bold))
                        .tracking(1.5)
                        .foregroundStyle(AppTheme.accent)
                    Text(identityName)
                        .font(.headline.weight(.semibold))
                        .lineLimit(1)
                    Text(identityDetail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Button(action: onChange) {
                    Text("Change")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(.thinMaterial, in: Capsule())
                        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.10), lineWidth: 1))
                }
                .buttonStyle(.plain)
            }

            HStack(spacing: 7) {
                identityPill(isRevoked ? "Revoked" : "Valid", color: isRevoked ? .red : .green)
                identityPill(profileTag, color: AppTheme.accent)
            }

            HStack(alignment: .lastTextBaseline, spacing: 6) {
                Text(daysRemaining.map { String($0) } ?? "—")
                    .font(.system(size: 42, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                Text("days")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                Spacer()
                if let remaining = daysRemaining {
                    Text(remaining == 1 ? "1 day left" : "\(remaining) days left")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                }
            }

            ProgressView(value: daysProgress)
                .tint(isRevoked ? .red : AppTheme.accent)
                .scaleEffect(y: 0.8)

            HStack(spacing: 6) {
                Label(
                    certificate != nil ? "Apple-verified certificate"
                        : account != nil ? "Apple ID profile" : "Verification required",
                    systemImage: certificate != nil || account != nil ? "checkmark.seal.fill" : "exclamationmark.shield"
                )
                .lineLimit(1)
                Spacer(minLength: 4)
                Text(expirationDate.map {
                    "Expires \($0.formatted(date: .abbreviated, time: .omitted))"
                } ?? "Expiry unavailable")
                    .lineLimit(1)
            }
            .font(.caption2.weight(.medium)).foregroundStyle(.secondary)
            HomeServiceStatusCard(
                container: container,
                certificateStatus: certificateStatus,
                account: serviceAccount,
                embedded: true
            )
        }
        .padding(17)
        .background {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(LinearGradient(
                    colors: [AppTheme.accent.opacity(0.16), Color.primary.opacity(0.025), .clear],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ))
        }
        .homeHairlineSurface(cornerRadius: 22)
        .padding(.horizontal)
    }

    private func identityPill(_ title: String, color: Color) -> some View {
        Text(title)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(color.opacity(0.11), in: Capsule())
    }
}

struct HomeImportPanel: View {
    @Binding var urlText: String
    @FocusState.Binding var urlFocused: Bool
    let onImportFile: () -> Void
    let onImportURL: () -> Void
    let onQuickSign: () -> Void
    let onWiFiTransfer: () -> Void
    let onDropArchive: (URL) -> Void

    private var pasteableHTTPSURL: String? {
        guard let value = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines),
              let url = URL(string: value), url.scheme?.lowercased() == "https", url.host != nil else { return nil }
        return value
    }

    var body: some View {
        VStack(spacing: 12) {
            Button(action: onImportFile) {
                VStack(spacing: 9) {
                    Image(systemName: "square.and.arrow.down")
                        .font(.system(size: 27, weight: .semibold))
                        .foregroundStyle(AppTheme.accent)
                    Text("Drop an IPA or TIPA here")
                        .font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                    Text("or tap to browse Files · hold for more options")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 112)
                .background(AppTheme.accent.opacity(0.035), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder(AppTheme.accent.opacity(0.48), style: StrokeStyle(lineWidth: 1.5, dash: [7, 5]))
                }
                .contentShape(RoundedRectangle(cornerRadius: 18))
            }
            .buttonStyle(.plain)
            .contextMenu {
                Button("Quick Sign", systemImage: "bolt.fill", action: onQuickSign)
                Button("Wi-Fi / WebDAV", systemImage: "wifi.router", action: onWiFiTransfer)
                Button("Browse Files", systemImage: "folder", action: onImportFile)
            }
            .dropDestination(for: URL.self) { urls, _ in
                guard let url = urls.first,
                      ["ipa", "tipa"].contains(url.pathExtension.lowercased()) else { return false }
                onDropArchive(url)
                return true
            }
            .accessibilityHint(
                "Drop an IPA or TIPA, tap to browse, or touch and hold for Quick Sign and Wi-Fi transfer."
            )

            HStack(spacing: 9) {
                Image(systemName: "link").font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                TextField("Paste an .ipa HTTPS link", text: $urlText)
                    .font(.subheadline).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .keyboardType(.URL).submitLabel(.go).focused($urlFocused).onSubmit(onImportURL)
                Button {
                    guard let pasteableHTTPSURL else { return }
                    urlText = pasteableHTTPSURL
                    urlFocused = true
                } label: {
                    Image(systemName: "doc.on.clipboard")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(AppTheme.accent)
                }
                .buttonStyle(.plain).disabled(pasteableHTTPSURL == nil).accessibilityLabel("Paste HTTPS link")
                Button(action: onImportURL) {
                    Image(systemName: "arrow.up.circle.fill").font(.title3).foregroundStyle(AppTheme.accent)
                }
                .buttonStyle(.plain).disabled(urlText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityLabel("Review download")
            }
            .padding(.horizontal, 14).frame(height: 50)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay { Capsule().strokeBorder(Color.primary.opacity(0.12), lineWidth: 1) }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal)
    }

}

struct HomeQuickActionsSection: View {
    let onImport: () -> Void
    let onURL: () -> Void
    let onCertificates: () -> Void
    let onSources: () -> Void

    private let columns = [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Quick Actions")
                .font(.headline)
                .padding(.horizontal)
            LazyVGrid(columns: columns, spacing: 10) {
                actionTile(
                    "Import IPA", detail: "From Files", symbol: "square.and.arrow.down",
                    tint: AppTheme.accent, action: onImport
                )
                actionTile(
                    "From URL", detail: "Download from URL", symbol: "link",
                    tint: AppTheme.accent, action: onURL
                )
                actionTile(
                    "Certificates", detail: "Manage identities", symbol: "checkmark.seal",
                    tint: AppTheme.accent, action: onCertificates
                )
                actionTile(
                    "Browse sources", detail: "Discover apps", symbol: "safari",
                    tint: AppTheme.accent, action: onSources
                )
            }
        }
        .padding(.horizontal)
    }

    private func actionTile(
        _ title: LocalizedStringKey,
        detail: LocalizedStringKey,
        symbol: String,
        tint: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top) {
                    Image(systemName: symbol)
                        .font(.headline.weight(.semibold))
                        .foregroundStyle(tint)
                    Spacer(minLength: 0)
                    Image(systemName: "arrow.up.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                Spacer(minLength: 0)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .minimumScaleFactor(0.85)
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 84, alignment: .leading)
            .padding(13)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 17, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 17, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.11), lineWidth: 1)
            }
        }
        .buttonStyle(.plain)
    }
}

struct HomeOverviewCard: View {
    let certificateCount: Int
    let sourceCount: Int
    let appCount: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(alignment: .firstTextBaseline) {
                Text("Overview")
                    .font(.headline)
                Spacer()
                Text("Library snapshot")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 8) {
                statBox("Sources", value: sourceCount, symbol: "antenna.radiowaves.left.and.right")
                statBox("Certs", value: certificateCount, symbol: "checkmark.seal")
                statBox("Apps", value: appCount, symbol: "square.stack")
            }
        }
        .padding(14)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 19, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 19, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.11), lineWidth: 1)
        }
        .padding(.horizontal)
    }

    private func statBox(_ title: String, value: Int, symbol: String) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Image(systemName: symbol)
                .font(.caption.weight(.semibold))
                .foregroundStyle(AppTheme.accent)
            Text(value, format: .number)
                .font(.title3.weight(.bold).monospacedDigit())
                .contentTransition(.numericText())
            Text(title)
                .font(.caption2.weight(.medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, minHeight: 75, alignment: .leading)
        .padding(9)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.07), lineWidth: 1)
        }
    }
}

private struct HomeHairlineSurface: ViewModifier {
    let cornerRadius: CGFloat

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .background(.ultraThinMaterial, in: shape)
            .overlay { shape.strokeBorder(Color.primary.opacity(0.11), lineWidth: 1) }
    }
}

extension View {
    func homeHairlineSurface(cornerRadius: CGFloat) -> some View {
        modifier(HomeHairlineSurface(cornerRadius: cornerRadius))
    }
}
