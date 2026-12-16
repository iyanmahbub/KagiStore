// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreArchives
import Storage
import SwiftUI
import UIKit

enum SigningContrast {
    static func foreground(on color: Color) -> Color {
        let uiColor = UIColor(color)
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        var alpha: CGFloat = 0
        guard uiColor.getRed(&red, green: &green, blue: &blue, alpha: &alpha) else { return .white }
        func linear(_ component: CGFloat) -> CGFloat {
            component <= 0.04045 ? component / 12.92 : pow((component + 0.055) / 1.055, 2.4)
        }
        let luminance = 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
        return luminance > 0.18 ? .black : .white
    }
}

struct SigningCapsuleOption: Identifiable {
    let title: String
    let value: String
    var id: String { value }
}

struct SigningCapsuleSelector: View {
    let title: String
    let options: [SigningCapsuleOption]
    @Binding var selection: String
    @Namespace private var selectionNamespace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 3) {
            ForEach(options, id: \.value) { option in
                Button {
                    withAnimation(reduceMotion ? nil : .spring(response: 0.32, dampingFraction: 0.78)) {
                        selection = option.value
                    }
                } label: {
                    Text(option.title)
                        .font(.caption.weight(selection == option.value ? .semibold : .medium))
                        .foregroundStyle(selection == option.value ? Color.primary : Color.secondary)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity)
                        .background {
                            if selection == option.value {
                                Capsule()
                                    .fill(.regularMaterial)
                                    .overlay(Capsule().strokeBorder(Color.primary.opacity(0.10), lineWidth: 1))
                                    .matchedGeometryEffect(id: "selected-pill", in: selectionNamespace)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selection == option.value ? .isSelected : [])
            }
        }
        .padding(4)
        .background(Capsule().fill(.ultraThinMaterial))
        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.12), lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }
}

struct SigningSheetAppHeader: View {
    let app: StoredLibraryApp
    let archiveURL: URL?
    @State private var archiveIconData: Data?

    private var fileSizeText: String {
        let size = archiveURL.flatMap { try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize }
        guard let size else { return "IPA size unavailable" }
        return ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)
    }

    var body: some View {
        HStack(spacing: 13) {
            Group {
                if let archiveIconData, let icon = UIImage(data: archiveIconData) {
                    Image(uiImage: icon).resizable().scaledToFill()
                } else {
                    ZStack {
                        RoundedRectangle(cornerRadius: 15, style: .continuous).fill(AppTheme.accent.gradient)
                        Text(String(app.name.prefix(1)).uppercased())
                            .font(.title2.bold())
                            .foregroundStyle(SigningContrast.foreground(on: AppTheme.accent))
                    }
                }
            }
            .frame(width: 54, height: 54)
            .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(app.name).font(.headline).lineLimit(1)
                Text(app.bundleIdentifier)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text("v\(app.version) · \(fileSizeText) · iOS \(app.minimumOSVersion ?? "minimum not declared")")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .crystalSurface(cornerRadius: 19, tint: AppTheme.accent)
        .accessibilityElement(children: .combine)
        .task(id: archiveURL?.absoluteString) {
            guard let archiveURL else { return }
            archiveIconData = await Task.detached(priority: .utility) {
                Self.loadArchiveIcon(at: archiveURL)
            }.value
        }
    }

    private static func loadArchiveIcon(at archiveURL: URL) -> Data? {
        do {
            let entries = try ZipArchiveService.listEntriesStreaming(at: archiveURL)
            guard let infoPath = entries.first(where: { path in
                let lower = path.path.lowercased()
                return lower.hasPrefix("payload/") && lower.contains(".app/") && lower.hasSuffix("/info.plist")
            })?.path else { return nil }
            let infoEntries = try ZipArchiveService.readEntriesStreaming(
                at: archiveURL,
                matchingPaths: Set([infoPath]),
                maximumUncompressedBytes: 4 * 1_024 * 1_024
            )
            guard let infoData = infoEntries.first?.data,
                  let info = try PropertyListSerialization.propertyList(from: infoData, format: nil) as? [String: Any] else {
                return nil
            }
            let iconDictionary = (info["CFBundleIcons"] as? [String: Any])?["CFBundlePrimaryIcon"] as? [String: Any]
            let declaredNames = (iconDictionary?["CFBundleIconFiles"] as? [String]) ?? []
            let appRoot = String(infoPath.dropLast("Info.plist".count))
            let candidates = entries
                .map(\.path)
                .filter { path in
                    let lower = path.lowercased()
                    guard lower.hasPrefix(appRoot.lowercased()),
                          ["png", "jpg", "jpeg"].contains(URL(fileURLWithPath: path).pathExtension.lowercased()) else { return false }
                    let base = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
                    return declaredNames.contains(where: { base == $0 || base.hasPrefix($0 + "@") })
                        || base.localizedCaseInsensitiveContains("appicon")
                }
                .sorted { lhs, rhs in
                    let leftScore = lhs.contains("@3x") ? 0 : (lhs.contains("@2x") ? 1 : 2)
                    let rightScore = rhs.contains("@3x") ? 0 : (rhs.contains("@2x") ? 1 : 2)
                    return leftScore < rightScore
                }
            guard let iconPath = candidates.first else { return nil }
            return try ZipArchiveService.readEntriesStreaming(
                at: archiveURL,
                matchingPaths: Set([iconPath]),
                maximumUncompressedBytes: 8 * 1_024 * 1_024
            ).first?.data
        } catch {
            return nil
        }
    }
}

struct SigningQuickPresetBar: View {
    let apply: (SigningQuickPreset) -> Void

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(SigningQuickPreset.allCases) { preset in
                    Button { apply(preset) } label: {
                        Label(preset.title, systemImage: preset.symbol)
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 9)
                            .foregroundStyle(Color.primary)
                            .background(.ultraThinMaterial, in: Capsule())
                            .overlay(Capsule().strokeBorder(Color.primary.opacity(0.12), lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint(preset.hint)
                }
            }
            .padding(.vertical, 2)
        }
        .scrollIndicators(.hidden)
    }
}

enum SigningQuickPreset: String, CaseIterable, Identifiable {
    case clean
    case clone
    case emulator
    case minimalQuota

    var id: String { rawValue }
    var title: String {
        switch self {
        case .clean: "Clean"
        case .clone: "Clone"
        case .emulator: "Emulator"
        case .minimalQuota: "Minimal Quota"
        }
    }
    var symbol: String {
        switch self {
        case .clean: "sparkles"
        case .clone: "plus.square.on.square"
        case .emulator: "gamecontroller"
        case .minimalQuota: "leaf"
        }
    }
    var hint: String {
        switch self {
        case .clean: "Uses the source app identity and minimal optional changes."
        case .clone: "Enables a distinct bundle identifier suffix for side-by-side installation."
        case .emulator: "Opens emulator-oriented capability choices; only profile-authorized entitlements can be applied."
        case .minimalQuota: "Prefers an existing certificate to avoid creating another free-team App ID."
        }
    }
}

struct SigningSectionCustomizationSheet: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("signingSheetPinnedSections") private var pinnedRaw = "App Customization,Extensions & App Groups,Capabilities & Tweaks,Post-Sign"
    @AppStorage("signingSheetSectionOrder") private var sectionOrderRaw = "App Customization|Extensions & App Groups|Capabilities & Tweaks|Post-Sign"
    @State private var sections = ["App Customization", "Extensions & App Groups", "Capabilities & Tweaks", "Post-Sign"]

    private var pinned: Set<String> {
        Set(pinnedRaw.split(separator: ",").map(String.init))
    }

    var body: some View {
        NavigationStack {
            List {
                Section("Pin sections and set order") {
                    ForEach(sections, id: \.self) { section in
                        Toggle(isOn: Binding(
                            get: { pinned.contains(section) },
                            set: { enabled in
                                var values = pinned
                                if enabled { values.insert(section) } else { values.remove(section) }
                                pinnedRaw = sections.filter(values.contains).joined(separator: ",")
                            }
                        )) {
                            Text(section)
                        }
                    }
                    .onMove { sections.move(fromOffsets: $0, toOffset: $1) }
                }
                Section {
                    Text("Pinned sections move before the other accordions. Drag rows to set the order used in Simple mode.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .onAppear {
                let saved = sectionOrderRaw.split(separator: "|").map(String.init)
                let known = ["App Customization", "Extensions & App Groups", "Capabilities & Tweaks", "Post-Sign"]
                sections = saved.filter(known.contains) + known.filter { !saved.contains($0) }
            }
            .onChange(of: sections) { _, value in sectionOrderRaw = value.joined(separator: "|") }
            .environment(\.editMode, .constant(.active))
            .navigationTitle("Customize Sheet")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }
}

struct SigningGlassActionBar: View {
    let isSigning: Bool
    let isPreflighting: Bool
    let canSign: Bool
    let installAfterSigning: Bool
    let startedAt: Date
    let logger: DiagnosticLogger
    let onInstallChange: (Bool) -> Void
    let onSign: () -> Void
    let onCancel: () -> Void

    @State private var activeStage = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let stages = ["Preparing IPA", "Processing Application", "Signing", "Completing"]

    var body: some View {
        VStack(spacing: 9) {
            if isSigning {
                HStack(spacing: 4) {
                    ForEach(stages.indices, id: \.self) { index in
                        Capsule()
                            .fill(index < activeStage ? Color.green : (index == activeStage ? AppTheme.accent : Color.secondary.opacity(0.22)))
                            .overlay {
                                if isSigning && index == activeStage && !reduceMotion {
                                    SigningActiveShimmer()
                                }
                            }
                            .clipShape(Capsule())
                            .frame(height: 3)
                    }
                }
                Text(stages[min(activeStage, stages.count - 1)])
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Toggle("Install After Signing", isOn: Binding(
                    get: { installAfterSigning },
                    set: onInstallChange
                ))
                .font(.caption)
                .tint(AppTheme.accent)
            }
            HStack(spacing: 10) {
                Button {
                    onSign()
                } label: {
                    HStack(spacing: 8) {
                        if isSigning || isPreflighting { ProgressView().tint(.white) }
                        Image(systemName: installAfterSigning ? "arrow.down.app.fill" : "signature")
                        Text(isSigning ? "Signing…" : (isPreflighting ? "Checking…" : (installAfterSigning ? "Sign & Install" : "Sign IPA")))
                            .font(.headline.weight(.semibold))
                    }
                    .foregroundStyle(SigningContrast.foreground(on: AppTheme.accent))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(AppTheme.accent.gradient, in: Capsule())
                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.30), lineWidth: 1))
                    .shadow(color: AppTheme.accent.opacity(0.30), radius: 12, x: 0, y: 6)
                }
                .buttonStyle(GlassActionPressStyle())
                .disabled(!canSign || isSigning || isPreflighting)
                .keyboardShortcut(.return, modifiers: [])
                .accessibilityHint("Starts the preflight checks and signs using the selected engine.")

                if isSigning {
                    Button(action: onCancel) {
                        Image(systemName: "xmark")
                            .font(.headline.weight(.bold))
                            .foregroundStyle(SigningContrast.foreground(on: .red))
                            .frame(width: 48, height: 48)
                            .background(Color.red.gradient, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Cancel signing")
                }
            }
        }
        .padding(.horizontal, 15)
        .padding(.top, 10)
        .padding(.bottom, 8)
        .background(.ultraThinMaterial)
        .overlay(alignment: .top) { Rectangle().fill(Color.primary.opacity(0.12)).frame(height: 1) }
        .task(id: "\(startedAt.timeIntervalSince1970)-\(isSigning)") {
            guard isSigning else { activeStage = 0; return }
            activeStage = 0
            let stream = await logger.stream(replayExisting: true)
            for await event in stream {
                guard !Task.isCancelled else { break }
                guard event.timestamp >= startedAt, event.domain == .library, event.operation == "signing" else { continue }
                let stage = event.stage
                let index: Int
                if stage.hasPrefix("archive-validation") || stage.hasPrefix("pre-flight-validation") { index = 0 }
                else if stage.hasPrefix("bundle-patch") { index = 1 }
                else if stage.hasPrefix("extension-signing") || stage.hasPrefix("code-signature") { index = 2 }
                else if stage.hasPrefix("archive-repack") { index = 3 }
                else { continue }
                if index > activeStage {
                    AppHaptics.navigationSelection()
                    if !reduceMotion {
                        withAnimation(.easeInOut(duration: 0.22)) { activeStage = index }
                    } else {
                        activeStage = index
                    }
                }
            }
        }
    }
}

private struct SigningActiveShimmer: View {
    @State private var isMoving = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geometry in
            Capsule()
                .fill(LinearGradient(colors: [.clear, .white.opacity(0.65), .clear], startPoint: .leading, endPoint: .trailing))
                .frame(width: max(geometry.size.width * 0.45, 8))
                .offset(x: isMoving ? geometry.size.width : -geometry.size.width * 0.45)
        }
        .clipped()
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.linear(duration: 1.15).repeatForever(autoreverses: false)) { isMoving = true }
        }
    }
}

private struct GlassActionPressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.975 : 1)
            .animation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.72), value: configuration.isPressed)
    }
}
