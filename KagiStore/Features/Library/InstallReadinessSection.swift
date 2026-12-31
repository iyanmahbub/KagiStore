//
//  InstallReadinessSection.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
import KagiStoreKit
#if canImport(UIKit)
    import UIKit
#endif

/// The three things that decide whether an install can start: free space, the
/// iOS floor the package declares, and the App IDs a free Apple ID has left.
///
/// All three are answered before the first byte is unpacked, and each failure
/// carries the one action that fixes it — a storage hint, a `MinimumOSVersion`
/// patch written into the package options, or dropping the embedded extensions to
/// save App IDs. The section never starts an install and never signs anything: it
/// changes package options, which the signing pipeline then revalidates.
struct InstallReadinessSection: View {
    let report: IPAInspectionReport

    @EnvironmentObject private var packageOptionsStore: PackageOptionsStore
    @EnvironmentObject private var signingStore: SigningStore

    @State private var freeBytes: Int64?
    /// Computed once in `.task`, because filling it writes the slot ledger.
    @State private var slotPlan: WeeklyAppIDPlan?
    @State private var showingStorageDetail = false
    @State private var didPatch = false

    private var deviceVersion: String {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"
    }

    private var storageVerdict: InstallReadiness.StorageVerdict? {
        guard let freeBytes else { return nil }
        return InstallReadiness.storageVerdict(
            freeBytes: freeBytes, packageBytes: report.packageBytes)
    }

    private var osVerdict: InstallReadiness.OSVerdict {
        InstallReadiness.osVerdict(
            packageMinimum: report.minimumOSVersion, deviceVersion: deviceVersion)
    }

    private var embeddedExtensionIdentifiers: [String] {
        report.extensionInventory.map(\.bundleIdentifier)
    }

    /// The slot arithmetic for this install, from the one ledger the whole app
    /// reads. The main app is one App ID and each embedded extension is another;
    /// an identifier that is already held this week costs nothing.
    private func makeSlotPlan() -> WeeklyAppIDPlan? {
        let identifiers = [report.bundleIdentifier] + embeddedExtensionIdentifiers
        let tracker = AppIDSlotTracker.shared
        tracker.ingest(bundleIdentifiers: identifiers)
        let slotReport = tracker.report()
        guard slotReport.capacity > 0 else { return nil }
        let held = Set(slotReport.occupied.map { $0.identifier.lowercased() })
        let fresh = Set(identifiers.map { $0.lowercased() }).subtracting(held)
        return WeeklyAppIDPlan(
            weeklyLimit: slotReport.capacity,
            used: slotReport.capacity - slotReport.free,
            required: fresh.count,
            bundleIdentifier: report.bundleIdentifier)
    }

    var body: some View {
        Section {
            storageRow
            osRow
            slotRow
        } header: {
            Text("Before install")
        } footer: {
            Text(
                "These checks run before anything is unpacked. They cover the space an install needs, the minimum iOS the package declares, and the App IDs a free Apple ID has left this week."
            )
        }
        .task(id: report.packageSHA256) {
            freeBytes = Self.availableCapacity()
            slotPlan = makeSlotPlan()
        }
    }

    // MARK: - Storage

    @ViewBuilder
    private var storageRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                verdictIcon(storageVerdict == .critical ? .failed : storageVerdict == .warning ? .warning : .passed)
                Text("Storage")
                    .font(.subheadline.weight(.medium))
                Spacer()
                if let freeBytes {
                    Text(Self.format(freeBytes))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            if let storageVerdict, let freeBytes {
                Text(storageDetail(verdict: storageVerdict, freeBytes: freeBytes))
                    .font(.footnote)
                    .foregroundStyle(storageVerdict == .critical ? Theme.danger : .secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if storageVerdict != .sufficient,
                    let shortfall = InstallReadiness.shortfall(
                        freeBytes: freeBytes, packageBytes: report.packageBytes)
                {
                    Button {
                        showingStorageDetail = true
                    } label: {
                        Label(
                            "Free up \(Self.format(shortfall))",
                            systemImage: "externaldrive.badge.minus"
                        )
                        .font(.footnote.weight(.semibold))
                    }
                    .buttonStyle(.borderless)
                }
            } else {
                Text("Measuring free space…")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
        .confirmationDialog(
            "Free up space",
            isPresented: $showingStorageDetail,
            titleVisibility: .visible
        ) {
            Button("Close other apps, then check again") {
                freeBytes = Self.availableCapacity()
            }
            Button("Open storage settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(
                "An install needs about 2.5× the package size: the archive, the re-signed payload, the packed result and the installer's staging copy all exist at the same time."
            )
        }
    }

    private func storageDetail(
        verdict: InstallReadiness.StorageVerdict,
        freeBytes: Int64
    ) -> String {
        let required = InstallReadiness.requiredFreeBytes(packageBytes: report.packageBytes)
        switch verdict {
        case .sufficient:
            return "\(Self.format(freeBytes)) free; this install needs about \(Self.format(required))."
        case .warning:
            return
                "\(Self.format(freeBytes)) free is below the \(Self.format(required)) this install may use. It can still fit, but signing may run out of room."
        case .critical:
            return
                "Only \(Self.format(freeBytes)) free. An install of this package needs about \(Self.format(required)) and will very likely fail."
        }
    }

    // MARK: - OS floor

    @ViewBuilder
    private var osRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                verdictIcon(osIconVerdict)
                Text("Minimum iOS")
                    .font(.subheadline.weight(.medium))
                Spacer()
                Text(report.minimumOSVersion ?? "Not declared")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            switch osVerdict {
            case .compatible:
                Text("This device runs iOS \(deviceVersion).")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            case .undeclared:
                Text("The package does not declare a minimum iOS version, so nothing to compare.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            case .tooNew(let packageMinimum, let device):
                Text(
                    "This package asks for iOS \(packageMinimum); this device runs \(device), so installation would be refused by the system."
                )
                .font(.footnote)
                .foregroundStyle(Theme.danger)
                .fixedSize(horizontal: false, vertical: true)
                if didPatch {
                    Label("MinimumOSVersion patched to \(deviceVersion)", systemImage: "checkmark.seal")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Theme.success)
                } else {
                    Button {
                        patchMinimumOS()
                    } label: {
                        Label("Patch MinimumOSVersion", systemImage: "wrench.and.screwdriver")
                            .font(.footnote.weight(.semibold))
                    }
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("installGuard.patchMinimumOS")
                }
            }
        }
        .padding(.vertical, 2)
    }

    private var osIconVerdict: ConnectionCheck.Verdict {
        switch osVerdict {
        case .compatible: return .passed
        case .undeclared: return .warning
        case .tooNew: return .failed
        }
    }

    /// Writes the patch into the package options the signing pipeline reads. The
    /// pipeline re-inspects the result, so a patch that does not take effect is
    /// still caught before signing.
    private func patchMinimumOS() {
        guard let patched = InstallReadiness.patchedMinimumOS(deviceVersion: deviceVersion) else {
            return
        }
        var options = packageOptionsStore.options
        options.minimumOS = patched
        packageOptionsStore.options = options
        didPatch = true
    }

    // MARK: - App ID slots

    @ViewBuilder
    private var slotRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                verdictIcon(slotVerdict)
                Text("Apple ID slots")
                    .font(.subheadline.weight(.medium))
                Spacer()
                if let slotPlan {
                    Text("\(slotPlan.required) of \(slotPlan.remaining)")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            if let slotPlan {
                Text(slotPlan.detailedSummary)
                    .font(.footnote)
                    .foregroundStyle(slotPlan.fits ? .secondary : Theme.danger)
                    .fixedSize(horizontal: false, vertical: true)
                // Only offered when it would actually help: a main app that does
                // not fit cannot be rescued by dropping extensions.
                if !slotPlan.fits, slotPlan.fitsWithoutExtensions,
                    !packageOptionsStore.options.removePlugins
                {
                    Button {
                        var options = packageOptionsStore.options
                        options.removePlugins = true
                        packageOptionsStore.options = options
                    } label: {
                        Label(
                            "Drop Extensions (Save \(slotPlan.extensionsSaved) App ID(s))",
                            systemImage: "puzzlepiece.extension"
                        )
                        .font(.footnote.weight(.semibold))
                    }
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("installGuard.dropExtensions")
                }
                if packageOptionsStore.options.removePlugins {
                    Label("Embedded extensions will be removed before signing", systemImage: "checkmark.seal")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Theme.success)
                }
            } else {
                Text(
                    "Add a signing identity to see how many of this week's App IDs this install uses."
                )
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }

    private var slotVerdict: ConnectionCheck.Verdict {
        guard let slotPlan else { return .warning }
        if slotPlan.fits { return .passed }
        return slotPlan.fitsWithoutExtensions ? .warning : .failed
    }

    // MARK: - Shared

    @ViewBuilder
    private func verdictIcon(_ verdict: ConnectionCheck.Verdict) -> some View {
        switch verdict {
        case .passed:
            Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.success)
        case .warning:
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.warning)
        case .failed:
            Image(systemName: "xmark.octagon.fill").foregroundStyle(Theme.danger)
        case .waiting, .running:
            Image(systemName: "circle.dotted").foregroundStyle(.secondary)
        }
    }

    /// Free space the install can count on.
    ///
    /// `volumeAvailableCapacityForImportantUsageKey` is the number iOS itself uses
    /// to admit an install: it counts space the system would purge for a request
    /// it considers important, which is why it is the right key here and plain
    /// `volumeAvailableCapacityKey` is not.
    static func availableCapacity() -> Int64? {
        let directory =
            (try? reportPackageDirectory()) ?? FileManager.default.temporaryDirectory
        let values = try? directory.resourceValues(forKeys: [
            .volumeAvailableCapacityForImportantUsageKey
        ])
        return values?.volumeAvailableCapacityForImportantUsage
    }

    private static func reportPackageDirectory() throws -> URL {
        try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask,
            appropriateFor: nil, create: false)
    }

    static func format(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowedUnits = [.useMB, .useGB]
        return formatter.string(fromByteCount: max(0, bytes))
    }
}
