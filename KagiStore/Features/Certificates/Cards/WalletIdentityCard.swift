// Copyright (c) KagiStore. All rights reserved.

import CoreMotion
import Foundation
import Storage
import SwiftUI
import UIKit

struct VaultWalletIdentity: Identifiable {
    enum Kind: Equatable { case certificate, appleID }

    let id: String
    let kind: Kind
    let title: String
    let subtitle: String
    let teamID: String
    let expirationDate: Date?
    let isHealthy: Bool
    let tint: Color
    let certificate: StoredCertificate?
    let account: StoredAppleIDAccount?
    let signedAppCount: Int

    var statusText: String {
        guard isHealthy else { return "Revoked or expired" }
        guard let expirationDate else { return "Active" }
        let days = max(0, Calendar.current.dateComponents([.day], from: .now, to: expirationDate).day ?? 0)
        return "Active · \(days)d left"
    }
}

@MainActor
private final class WalletMotionModel: ObservableObject {
    @Published var pitch = 0.0
    @Published var roll = 0.0
    private let manager = CMMotionManager()

    func start() {
        guard manager.isDeviceMotionAvailable, !manager.isDeviceMotionActive else { return }
        // A 30 Hz update is smooth enough for tilt while halving sensor/main-thread wakeups.
        manager.deviceMotionUpdateInterval = 1.0 / 30.0
        manager.startDeviceMotionUpdates(to: .main) { @Sendable [weak self] motion, _ in
            guard let motion else { return }
            let pitch = min(8, max(-8, motion.attitude.pitch * 7))
            let roll = min(8, max(-8, motion.attitude.roll * 7))
            Task { @MainActor [weak self] in
                self?.pitch = pitch
                self?.roll = roll
            }
        }
    }

    func stop() {
        manager.stopDeviceMotionUpdates()
        pitch = 0
        roll = 0
    }
}

struct WalletIdentityCard: View {
    let identity: VaultWalletIdentity
    let isActive: Bool
    let signedApps: [StoredLibraryApp]
    let onTap: () -> Void
    let onExpand: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var motion = WalletMotionModel()
    @State private var drag = CGSize.zero
    @State private var glowing = false

    private var statusColor: Color {
        identity.isHealthy
            ? Color(red: 0.13, green: 0.77, blue: 0.37)
            : Color(red: 0.94, green: 0.27, blue: 0.27)
    }

    var body: some View {
        Button(action: onTap) {
            cardContent
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: 232, alignment: .topLeading)
                .background { cardBackground }
                .rotation3DEffect(
                    .degrees(reduceMotion ? 0 : motion.pitch - Double(drag.height) * 0.04),
                    axis: (x: 1, y: 0, z: 0)
                )
                .rotation3DEffect(
                    .degrees(reduceMotion ? 0 : motion.roll + Double(drag.width) * 0.035),
                    axis: (x: 0, y: 1, z: 0)
                )
                .scaleEffect(reduceMotion || isActive ? 1 : 0.98)
                .contentShape(RoundedRectangle(cornerRadius: 28))
                .drawingGroup()
                .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
                .clipped()
        }
        .buttonStyle(.plain)
        .simultaneousGesture(
            DragGesture(minimumDistance: 8)
                .onChanged { if !reduceMotion { drag = $0.translation } }
                .onEnded { _ in withAnimation(reduceMotion ? nil : .spring) { drag = .zero } }
        )
        .onTapGesture(count: 2, perform: onExpand)
        .onLongPressGesture(minimumDuration: 0.35, perform: onExpand)
        .onAppear(perform: updateActiveMotion)
        .onChange(of: isActive) { _, _ in updateActiveMotion() }
        .onChange(of: reduceMotion) { _, _ in updateActiveMotion() }
        .onDisappear { motion.stop() }
        .accessibilityIdentifier("vault.identity.\(identity.id)")
        .accessibilityAction(named: Text("Show identity details"), onExpand)
    }

    @MainActor
    private func updateActiveMotion() {
        guard isActive, !reduceMotion else {
            motion.stop()
            drag = .zero
            glowing = false
            return
        }
        motion.start()
        guard !glowing else { return }
        withAnimation(.easeInOut(duration: 1.7).repeatForever(autoreverses: true)) {
            glowing = true
        }
    }

    private var cardContent: some View {
        VStack(alignment: .leading, spacing: 15) {
            identityHeader
            identityStatus
            identityTeamSummary
            identityFooter
        }
    }

    private var identityHeader: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(
                systemName: identity.kind == .certificate
                    ? "person.text.rectangle.fill"
                    : "person.crop.square.filled.and.at.rectangle"
            )
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(identity.tint)
                .frame(width: 46, height: 46)
                .background(identity.tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 14))
            VStack(alignment: .leading, spacing: 3) {
                Text(identity.title)
                    .font(.headline.weight(.semibold))
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Text(identity.subtitle)
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.66))
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            VStack(spacing: 5) {
                ExpiryCountdownRing(expirationDate: identity.expirationDate, size: 42)
                Image(systemName: "checkmark.seal.fill")
                    .foregroundStyle(identity.isHealthy ? statusColor : .white.opacity(0.34))
                    .font(.caption)
                    .accessibilityLabel(identity.isHealthy ? "Verified identity" : "Identity needs attention")
            }
        }
    }

    private var identityStatus: some View {
        HStack(spacing: 7) {
            Circle()
                .fill(statusColor)
                .frame(width: 7, height: 7)
                .shadow(color: statusColor.opacity(glowing ? 0.9 : 0.35), radius: glowing ? 8 : 3)
            Text(identity.statusText)
                .font(.caption.weight(.semibold).monospacedDigit())
            Text(identity.kind == .certificate ? "P12" : "APPLE ID")
                .font(.system(size: 9, weight: .bold, design: .rounded))
                .tracking(0.8)
                .foregroundStyle(.white.opacity(0.63))
                .padding(.horizontal, 7)
                .padding(.vertical, 4)
                .background(.white.opacity(0.08), in: Capsule())
        }
        .foregroundStyle(statusColor)
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(statusColor.opacity(0.12), in: Capsule())
        .overlay(Capsule().strokeBorder(statusColor.opacity(0.25), lineWidth: 1))
    }

    private var identityTeamSummary: some View {
        HStack(alignment: .bottom) {
            VStack(alignment: .leading, spacing: 4) {
                Text("TEAM ID")
                    .font(.system(size: 9, weight: .bold, design: .rounded))
                    .tracking(1.1)
                    .foregroundStyle(.white.opacity(0.48))
                Text(identity.teamID.isEmpty ? "Team information unavailable" : identity.teamID)
                    .font(.caption.monospaced().weight(.medium))
                    .foregroundStyle(.white.opacity(0.9))
            }
            Spacer()
            if identity.kind == .appleID, let account = identity.account {
                VStack(alignment: .trailing, spacing: 4) {
                    Text("APP IDS")
                        .font(.system(size: 9, weight: .bold, design: .rounded))
                        .tracking(1.1)
                        .foregroundStyle(.white.opacity(0.48))
                    Text("\(account.registeredAppIDCount) registered")
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.9))
                }
            } else {
                VStack(alignment: .trailing, spacing: 4) {
                    Text("SIGNED APPS")
                        .font(.system(size: 9, weight: .bold, design: .rounded))
                        .tracking(1.1)
                        .foregroundStyle(.white.opacity(0.48))
                    Text("\(identity.signedAppCount) apps")
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.9))
                }
            }
        }
    }

    private var identityFooter: some View {
        HStack(spacing: 6) {
            Image(systemName: "server.rack")
            Text(identity.account?.anisetteServerURL.host ?? "Local certificate vault")
                .lineLimit(1)
            Text(identity.account == nil ? "· P12" : "· Anisette v3")
            Spacer(minLength: 0)
            Text("TAP FOR DETAILS")
                .font(.system(size: 8, weight: .bold, design: .rounded))
                .tracking(0.8)
        }
        .font(.caption2)
        .foregroundStyle(.white.opacity(0.55))
    }

    private var cardBackground: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .fill(Color(red: 0.035, green: 0.045, blue: 0.065))
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .fill(LinearGradient(
                    colors: [
                        identity.tint.opacity(0.31),
                        Color(red: 0.08, green: 0.10, blue: 0.14),
                        Color(red: 0.04, green: 0.05, blue: 0.07)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ))
                .overlay(alignment: .topLeading) {
                    RoundedRectangle(cornerRadius: 28, style: .continuous)
                        .fill(RadialGradient(
                            colors: [identity.tint.opacity(0.22), .clear],
                            center: .topLeading,
                            startRadius: 2,
                            endRadius: 300
                        ))
                }
                .overlay {
                    LinearGradient(
                        colors: [.white.opacity(0.17), .clear, identity.tint.opacity(0.09), .clear],
                        startPoint: UnitPoint(x: max(0, min(1, 0.15 + CGFloat(motion.roll) * 0.04)), y: 0),
                        endPoint: UnitPoint(x: min(1, max(0, 0.9 + CGFloat(motion.roll) * 0.04)), y: 1)
                    )
                    .blendMode(.screen)
                    .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
                    .allowsHitTesting(false)
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 28, style: .continuous)
                        .strokeBorder(
                            isActive ? statusColor.opacity(glowing ? 0.8 : 0.35) : .white.opacity(0.13),
                            lineWidth: isActive ? 1.2 : 1
                        )
                }
                .shadow(
                    color: isActive ? statusColor.opacity(glowing ? 0.22 : 0.08) : .black.opacity(0.25),
                    radius: isActive ? 22 : 12,
                    y: 9
                )
        }
        .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
    }
}
