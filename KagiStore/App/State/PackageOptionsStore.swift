//
//  PackageOptionsStore.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import SwiftUI
import KagiStoreKit

/// A reusable, non-secret package customization snapshot. Picked images and
/// injection URLs are deliberately excluded; Files permissions must be
/// granted again, and every signing run still validates profile authorization.
struct PackageOptionsPreset: Codable, Equatable, Identifiable {
    let id: UUID
    let name: String
    let options: PackageEditOptions
    let injectionOptions: InjectionOptions
    let appGroups: Set<String>
    let entitlementOverrides: Data?
    private let hasMalformedData: Bool

    init(
        id: UUID = UUID(), name: String, options: PackageEditOptions,
        injectionOptions: InjectionOptions = InjectionOptions(),
        appGroups: Set<String>, entitlementOverrides: Data?
    ) {
        var safeOptions = options
        safeOptions.iconPNG = nil
        self.id = id
        self.name = name
        self.options = safeOptions
        self.injectionOptions = injectionOptions
        self.appGroups = appGroups
        self.entitlementOverrides = entitlementOverrides
        hasMalformedData = false
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case name
        case options
        case injectionOptions
        case appGroups
        case entitlementOverrides
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        var malformed = false
        do { id = try container.decode(UUID.self, forKey: .id) } catch { id = UUID(); malformed = true }
        do { name = try container.decode(String.self, forKey: .name) } catch { name = ""; malformed = true }
        do { options = try container.decode(PackageEditOptions.self, forKey: .options) } catch {
            options = PackageEditOptions(); malformed = true
        }
        if container.contains(.injectionOptions) {
            do {
                injectionOptions = try container.decode(InjectionOptions.self, forKey: .injectionOptions)
            } catch {
                injectionOptions = InjectionOptions()
                malformed = true
            }
        } else {
            // Presets saved before tweak-link settings were added remain readable.
            injectionOptions = InjectionOptions()
        }
        do { appGroups = try container.decode(Set<String>.self, forKey: .appGroups) } catch { appGroups = []; malformed = true }
        do {
            entitlementOverrides = try container.decodeIfPresent(Data.self, forKey: .entitlementOverrides)
        } catch {
            entitlementOverrides = nil
            malformed = true
        }
        hasMalformedData = malformed
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(options, forKey: .options)
        try container.encode(injectionOptions, forKey: .injectionOptions)
        try container.encode(appGroups, forKey: .appGroups)
        try container.encodeIfPresent(entitlementOverrides, forKey: .entitlementOverrides)
    }

    var isValid: Bool {
        !hasMalformedData
            && !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && name.count <= 48
            && !name.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
            && options.iconPNG == nil
            && (options.infoPlistOverrides?.count ?? 0) <= 1_048_576
            && injectionOptions.removeLoadCommands.count <= 1_000
            && injectionOptions.removeLoadCommands.allSatisfy {
                !$0.isEmpty && $0.utf8.count <= 1_024
            }
            && (injectionOptions.customRelativePath.map(Self.isSafeRelativeInjectionPath) ?? true)
            && (injectionOptions.customPathsByPayload?.count ?? 0) <= 100
            && (injectionOptions.customPathsByPayload?.allSatisfy {
                !$0.key.isEmpty && $0.key.utf8.count <= 255
                    && Self.isSafeRelativeInjectionPath($0.value)
            } ?? true)
            && (injectionOptions.disabledPayloadNames?.count ?? 0) <= 100
            && (injectionOptions.disabledPayloadNames?.allSatisfy {
                !$0.isEmpty && $0.utf8.count <= 255
            } ?? true)
            && (injectionOptions.extensionTargetsByPayload?.count ?? 0) <= 100
            && (injectionOptions.extensionTargetsByPayload?.allSatisfy {
                !$0.key.isEmpty && $0.key.utf8.count <= 255
                    && $0.value.count <= 100
                    && $0.value.allSatisfy {
                        !$0.isEmpty && $0.utf8.count <= 255
                            && $0.hasSuffix(".appex")
                            && !$0.contains("/")
                    }
            } ?? true)
            && appGroups.count <= 100
            && appGroups.allSatisfy { !$0.isEmpty && $0.utf8.count <= 255 }
            && (entitlementOverrides.map {
                $0.count <= EntitlementOverrides.maximumImportedPropertyListBytes
                    && (try? EntitlementOverrides(propertyListData: $0)) != nil
            } ?? true)
    }

    private static func isSafeRelativeInjectionPath(_ value: String) -> Bool {
        guard !value.isEmpty, value.utf8.count <= 512,
            !value.hasPrefix("/"), !value.hasSuffix("/"),
            !value.contains("\\"),
            !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
        else { return false }
        let components = value.split(separator: "/", omittingEmptySubsequences: false)
        return !components.isEmpty
            && components.allSatisfy {
                !$0.isEmpty && $0 != "." && $0 != ".." && $0 != "_CodeSignature"
            }
    }
}

/// Package customization applied to installs: metadata edits, tweak
/// payloads, entitlement requests, and app-group selection.
///
/// Current edits are global until reset and can be snapshotted as bounded
/// named presets. Picked payload files live only for the session, since file
/// access has to be re-granted after a relaunch.
@MainActor
final class PackageOptionsStore: ObservableObject {
    @Published var options: PackageEditOptions {
        didSet { save() }
    }
    @Published var injectionOptions: InjectionOptions {
        didSet { save() }
    }
    @Published var selectedAppGroups: Set<String> {
        didSet { save() }
    }
    /// Validated requested-entitlement values. These are requests only; the
    /// signing pipeline still reconciles them against the selected profile.
    @Published private(set) var entitlementOverrideValues: [String: Any]
    @Published private(set) var presets: [PackageOptionsPreset] = []
    private var entitlementOverridePlistData: Data?
    /// Payloads chosen this session, in pick order.
    @Published var injections: [URL] = []

    private static let defaultsKey = "package-options"
    private static let maximumPresets = 12
    private static let maximumSavedBytes = 8 * 1_024 * 1_024
    private let defaults: UserDefaults
    private let injectionWorkspace = FileManager.default.temporaryDirectory
        .appendingPathComponent("KagiStore-tweaks-\(UUID().uuidString)", isDirectory: true)

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.defaultsKey),
            data.count <= Self.maximumSavedBytes,
            let saved = try? JSONDecoder().decode(Saved.self, from: data)
        {
            options = saved.options ?? PackageEditOptions()
            injectionOptions = saved.injectionOptions ?? InjectionOptions()
            selectedAppGroups = saved.appGroups ?? []
            if let data = saved.entitlementOverrides,
                data.count <= EntitlementOverrides.maximumImportedPropertyListBytes,
                let snapshot = try? EntitlementOverrides(propertyListData: data),
                let values = try? snapshot.propertyListValues()
            {
                entitlementOverridePlistData = data
                entitlementOverrideValues = values
            } else {
                entitlementOverridePlistData = nil
                entitlementOverrideValues = [:]
            }
            presets = Array((saved.presets ?? []).filter(\.isValid).prefix(Self.maximumPresets))
        } else {
            options = PackageEditOptions()
            injectionOptions = InjectionOptions()
            selectedAppGroups = []
            entitlementOverridePlistData = nil
            entitlementOverrideValues = [:]
            presets = []
        }
    }

    private struct Saved: Codable {
        var options: PackageEditOptions?
        var injectionOptions: InjectionOptions?
        var appGroups: Set<String>?
        var entitlementOverrides: Data?
        var presets: [PackageOptionsPreset]?

        private enum CodingKeys: String, CodingKey {
            case options
            case injectionOptions
            case appGroups
            case entitlementOverrides
            case presets
        }

        init(
            options: PackageEditOptions?,
            injectionOptions: InjectionOptions?,
            appGroups: Set<String>?,
            entitlementOverrides: Data?,
            presets: [PackageOptionsPreset]?
        ) {
            self.options = options
            self.injectionOptions = injectionOptions
            self.appGroups = appGroups
            self.entitlementOverrides = entitlementOverrides
            self.presets = presets
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            options = try container.decodeIfPresent(PackageEditOptions.self, forKey: .options)
            injectionOptions = try container.decodeIfPresent(InjectionOptions.self, forKey: .injectionOptions)
            appGroups = try container.decodeIfPresent(Set<String>.self, forKey: .appGroups)
            entitlementOverrides = try container.decodeIfPresent(Data.self, forKey: .entitlementOverrides)
            // A damaged preset list should not discard otherwise readable active options.
            presets = try? container.decode([PackageOptionsPreset].self, forKey: .presets)
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encodeIfPresent(options, forKey: .options)
            try container.encodeIfPresent(injectionOptions, forKey: .injectionOptions)
            try container.encodeIfPresent(appGroups, forKey: .appGroups)
            try container.encodeIfPresent(entitlementOverrides, forKey: .entitlementOverrides)
            try container.encodeIfPresent(presets, forKey: .presets)
        }
    }

    private func save() {
        try? persist(presets: presets)
    }

    private func persist(presets: [PackageOptionsPreset]) throws {
        var persistedOptions = options
        // User-selected icon bytes are intentionally session-only; writing
        // image payloads into UserDefaults would retain large untrusted blobs.
        persistedOptions.iconPNG = nil
        let saved = Saved(
            options: persistedOptions,
            injectionOptions: injectionOptions,
            appGroups: selectedAppGroups,
            entitlementOverrides: entitlementOverridePlistData,
            presets: presets)
        let data = try JSONEncoder().encode(saved)
        guard data.count <= Self.maximumSavedBytes else {
            throw StoreError.preconditionFailed(
                "Package Options and saved presets exceed the local storage limit.")
        }
        defaults.set(data, forKey: Self.defaultsKey)
    }

    /// The edits to hand the pipeline, or nil when nothing is configured.
    var installEdits: PackageEditOptions? {
        options.isEmpty ? nil : options
    }

    /// The app-group selection as the pipeline wants it.
    var installAppGroups: Set<String>? {
        selectedAppGroups.isEmpty ? nil : selectedAppGroups
    }

    /// True when an install would carry anything custom.
    var isCustomized: Bool {
        installEdits != nil || !injections.isEmpty || !persistentTweakEntries.isEmpty || installAppGroups != nil
            || !entitlementOverrideValues.isEmpty
    }

    /// Import entitlement requests from a bounded plist dictionary. Plist
    /// structure is checked here; authorization remains the signer's job.
    func importEntitlementOverrides(from data: Data) throws {
        guard data.count <= EntitlementOverrides.maximumImportedPropertyListBytes else {
            throw EntitlementOverrides.ValidationError.propertyListTooLarge
        }
        let snapshot = try EntitlementOverrides(propertyListData: data)
        let values = try snapshot.propertyListValues()
        let storedData = try PropertyListSerialization.data(
            fromPropertyList: values, format: .binary, options: 0)
        guard storedData.count <= EntitlementOverrides.maximumImportedPropertyListBytes else {
            throw EntitlementOverrides.ValidationError.propertyListTooLarge
        }
        entitlementOverridePlistData = storedData
        entitlementOverrideValues = values
        save()
    }

    /// Replace requests with the edited dictionary, preserving only values
    /// that Foundation can encode as a property list within the import limit.
    func setEntitlementOverrides(_ values: [String: Any]) throws {
        let snapshot = EntitlementOverrides(values)
        let checkedValues = try snapshot.propertyListValues()
        let data = try PropertyListSerialization.data(
            fromPropertyList: checkedValues, format: .binary, options: 0)
        guard data.count <= EntitlementOverrides.maximumImportedPropertyListBytes else {
            throw EntitlementOverrides.ValidationError.propertyListTooLarge
        }
        entitlementOverridePlistData = checkedValues.isEmpty ? nil : data
        entitlementOverrideValues = checkedValues
        save()
    }

    /// A fresh dictionary is handed to each immutable install request.
    var installEntitlementOverrides: [String: Any] {
        entitlementOverrideValues
    }

    func savePreset(named name: String) throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 48,
            !trimmed.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
        else {
            throw StoreError.preconditionFailed("Preset names must be 1–48 visible characters.")
        }
        let existing = presets.first {
            $0.name.compare(
                trimmed, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        }
        guard existing != nil || presets.count < Self.maximumPresets else {
            throw StoreError.preconditionFailed("You can save up to 12 Package Options presets.")
        }
        let preset = PackageOptionsPreset(
            id: existing?.id ?? UUID(),
            name: trimmed,
            options: options,
            injectionOptions: injectionOptions,
            appGroups: selectedAppGroups,
            entitlementOverrides: entitlementOverridePlistData)
        guard preset.isValid else {
            throw StoreError.preconditionFailed("This configuration exceeds safe preset limits.")
        }
        var updated = presets.filter { $0.id != preset.id }
        updated.append(preset)
        updated.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        try persist(presets: updated)
        presets = updated
    }

    func applyPreset(_ id: UUID) throws {
        guard let preset = presets.first(where: { $0.id == id }), preset.isValid else {
            throw StoreError.preconditionFailed("That package preset is unavailable or invalid.")
        }
        let values: [String: Any]
        if let data = preset.entitlementOverrides {
            let snapshot = try EntitlementOverrides(propertyListData: data)
            values = try snapshot.propertyListValues()
        } else {
            values = [:]
        }
        var appliedOptions = preset.options
        // Icons are session-only and are not part of a preset. Preserve the
        // current picked image rather than silently clearing or replacing it.
        appliedOptions.iconPNG = options.iconPNG
        options = appliedOptions
        injectionOptions = preset.injectionOptions
        selectedAppGroups = preset.appGroups
        entitlementOverridePlistData = preset.entitlementOverrides
        entitlementOverrideValues = values
        save()
    }

    func deletePreset(_ id: UUID) throws {
        let updated = presets.filter { $0.id != id }
        guard updated.count != presets.count else {
            throw StoreError.preconditionFailed("That package preset no longer exists.")
        }
        try persist(presets: updated)
        presets = updated
    }

    /// Copies a user-selected tweak into an app-owned, session-only workspace
    /// while its security-scoped URL is available. Returns a user-facing error
    /// instead of retaining an external URL that may stop resolving later.
    @discardableResult
    func addInjection(_ url: URL) -> String? {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            try validateInjectionSource(url)
            guard !injections.contains(where: { $0.lastPathComponent == url.lastPathComponent }) else {
                throw StoreError.preconditionFailed("A payload named \(url.lastPathComponent) is already selected.")
            }
            try FileManager.default.createDirectory(
                at: injectionWorkspace, withIntermediateDirectories: true)
            let payloadDirectory = injectionWorkspace.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: payloadDirectory, withIntermediateDirectories: false)
            let destination = payloadDirectory.appendingPathComponent(url.lastPathComponent)
            do {
                try FileManager.default.copyItem(at: url, to: destination)
            } catch {
                try? FileManager.default.removeItem(at: payloadDirectory)
                throw error
            }
            injections.append(destination)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    func removeInjections(at offsets: IndexSet) {
        let removedNames = Set(
            offsets.compactMap { index in
                injections.indices.contains(index) ? injections[index].lastPathComponent : nil
            })
        for index in offsets where injections.indices.contains(index) {
            try? FileManager.default.removeItem(at: injections[index].deletingLastPathComponent())
        }
        injections.remove(atOffsets: offsets)

        // Do not let stale per-file controls silently affect a later import
        // that happens to reuse a removed payload's filename.
        let remainingNames = Set(injections.map(\.lastPathComponent))
        var updated = injectionOptions
        var customPaths = updated.customPathsByPayload ?? [:]
        var extensionTargets = updated.extensionTargetsByPayload ?? [:]
        var disabled = updated.disabledPayloadNames ?? []
        for name in removedNames where !remainingNames.contains(name) {
            customPaths.removeValue(forKey: name)
            extensionTargets.removeValue(forKey: name)
            disabled.remove(name)
        }
        updated.customPathsByPayload = customPaths.isEmpty ? nil : customPaths
        updated.extensionTargetsByPayload = extensionTargets.isEmpty ? nil : extensionTargets
        updated.disabledPayloadNames = disabled.isEmpty ? nil : disabled
        injectionOptions = updated
    }

    private func validateInjectionSource(_ url: URL) throws {
        let fileManager = FileManager.default
        let ext = url.pathExtension.lowercased()
        guard ["dylib", "deb", "framework", "bundle", "appex"].contains(ext),
            let root = try? url.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
            root.isSymbolicLink != true
        else {
            throw StoreError.preconditionFailed("Choose a .dylib, .deb, dynamic .framework, resource .bundle, or validated .appex payload.")
        }

        if ext == "dylib" || ext == "deb" {
            let maximum = ext == "deb" ? 256 * 1_024 * 1_024 : 512 * 1_024 * 1_024
            guard root.isRegularFile == true, let size = root.fileSize, size > 0, size <= maximum else {
                throw StoreError.preconditionFailed("The selected tweak file is empty, oversized, or not a regular file.")
            }
            if ext == "dylib" {
                try validateDylib(at: url)
            }
            return
        }

        guard root.isDirectory == true,
            let enumerator = fileManager.enumerator(
                at: url,
                includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey],
                options: [])
        else { throw StoreError.preconditionFailed("The selected bundle folder could not be inspected.") }
        var count = 0
        var total: Int64 = 0
        for case let item as URL in enumerator {
            let values = try item.resourceValues(
                forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            count += 1
            guard count <= 10_000, values.isSymbolicLink != true,
                values.isDirectory == true || values.isRegularFile == true
            else { throw StoreError.preconditionFailed("Bundle contains an unsafe file or symbolic link.") }
            if values.isRegularFile == true {
                let size = Int64(values.fileSize ?? -1)
                let (nextTotal, overflow) = total.addingReportingOverflow(size)
                guard !overflow, size >= 0, size <= 536_870_912, nextTotal <= 1_073_741_824 else {
                    throw StoreError.preconditionFailed("Bundle exceeds the safe import size limits.")
                }
                total = nextTotal
            }
        }
        let infoURL = url.appendingPathComponent("Info.plist")
        guard let infoData = try? Data(contentsOf: infoURL),
            let info = try? PropertyListSerialization.propertyList(
                from: infoData, options: [], format: nil) as? [String: Any],
            let packageType = info["CFBundlePackageType"] as? String
        else {
            throw StoreError.preconditionFailed("The selected bundle has no readable Info.plist.")
        }
        if ext == "bundle" {
            guard packageType == "BNDL" else {
                throw StoreError.preconditionFailed("The selected resource bundle is not a BNDL package.")
            }
        } else if ext == "appex" {
            guard packageType == "XPC!",
                let extensionIdentifier = info["CFBundleIdentifier"] as? String,
                Self.isValidExtensionBundleIdentifier(extensionIdentifier),
                let extensionPoint = (info["NSExtension"] as? [String: Any])?["NSExtensionPointIdentifier"] as? String,
                !extensionPoint.isEmpty,
                let executable = Bundle(url: url)?.executableURL
            else {
                throw StoreError.preconditionFailed(
                    "The selected .appex has invalid XPC! metadata, bundle identifier, extension point, or executable.")
            }
            try validateAppExtensionExecutable(at: executable)
        } else {
            guard let executable = Bundle(url: url)?.executableURL else {
                throw StoreError.preconditionFailed("The selected framework has no declared executable.")
            }
            try validateDylib(at: executable)
        }
    }

    private func validateDylib(at url: URL) throws {
        do {
            let image = try MachOImage(data: Data(contentsOf: url, options: [.mappedIfSafe]))
            guard image.fileType == 6 else {
                throw StoreError.preconditionFailed("The selected payload executable is not a Mach-O dynamic library.")
            }
        } catch let error as StoreError {
            throw error
        } catch {
            throw StoreError.preconditionFailed("The selected payload is not a supported thin 64-bit Mach-O library.")
        }
    }

    private func validateAppExtensionExecutable(at url: URL) throws {
        do {
            let image = try MachOImage(data: Data(contentsOf: url, options: [.mappedIfSafe]))
            guard image.fileType == 2 else {
                throw StoreError.preconditionFailed("The .appex executable is not a Mach-O app executable.")
            }
        } catch let error as StoreError {
            throw error
        } catch {
            throw StoreError.preconditionFailed("The .appex executable is not a supported thin 64-bit Mach-O app executable.")
        }
    }

    private static func isValidExtensionBundleIdentifier(_ value: String) -> Bool {
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count >= 3
            && parts.allSatisfy { part in
                !part.isEmpty && part.first!.isLetter
                    && part.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" }
            } && value.utf8.count <= 255
    }

    /// Every app group any imported profile grants, for the picker.
    func grantedAppGroups(from profiles: [ProvisioningProfile]) -> [String] {
        var groups: Set<String> = []
        for profile in profiles {
            if let granted = profile.entitlements["com.apple.security.application-groups"] as? [String] {
                groups.formUnion(granted)
            }
        }
        return groups.sorted()
    }

    func reset() {
        try? FileManager.default.removeItem(at: injectionWorkspace)
        injections = []
        options = PackageEditOptions()
        injectionOptions = InjectionOptions()
        selectedAppGroups = []
        entitlementOverridePlistData = nil
        entitlementOverrideValues = [:]
        save()
    }
}
