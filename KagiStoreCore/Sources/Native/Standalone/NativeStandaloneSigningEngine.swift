// Copyright (c) KagiStore. All rights reserved.

import KagiNativeSignC
import Darwin
import Foundation

/// Independent local IPA and bundle signer backed only by the additive prefixed C engine.
public struct NativeStandaloneSigningEngine: Sendable {
    public struct Options: Sendable {
        public var bundleIdentifier: String?
        public var displayName: String?
        public var version: String?
        public var shortVersion: String?
        public var entitlementsXML: Data?
        public var iconPNG: Data?
        public var appGroups: [String]?
        public var tweakPaths: [String]
        public var hookFrameworkPath: String?
        public var removePlugins: Bool
        public var removeWatch: Bool
        public var removeURLSchemes: Bool
        public var fileSharing: Bool
        public var minimumOSVersion: String?
        public var compressionLevel: Int32

        public init(
            bundleIdentifier: String? = nil, displayName: String? = nil, version: String? = nil,
            shortVersion: String? = nil, entitlementsXML: Data? = nil, iconPNG: Data? = nil,
            appGroups: [String]? = nil, tweakPaths: [String] = [], hookFrameworkPath: String? = nil,
            removePlugins: Bool = false, removeWatch: Bool = false, removeURLSchemes: Bool = false,
            fileSharing: Bool = false, minimumOSVersion: String? = nil, compressionLevel: Int32 = 6
        ) {
            self.bundleIdentifier = bundleIdentifier
            self.displayName = displayName
            self.version = version
            self.shortVersion = shortVersion
            self.entitlementsXML = entitlementsXML
            self.iconPNG = iconPNG
            self.appGroups = appGroups
            self.tweakPaths = tweakPaths
            self.hookFrameworkPath = hookFrameworkPath
            self.removePlugins = removePlugins
            self.removeWatch = removeWatch
            self.removeURLSchemes = removeURLSchemes
            self.fileSharing = fileSharing
            self.minimumOSVersion = minimumOSVersion
            self.compressionLevel = compressionLevel
        }
    }

    public enum SigningError: Error, LocalizedError {
        case inputMissing
        case core(String)

        public var errorDescription: String? {
            switch self {
            case .inputMissing: "IPA, application, provisioning profile, PKCS#12 identity, and output path are required."
            case .core(let message): "Native standalone signing failed: \(message)"
            }
        }
    }

    public init() {}

    public func signIPA(
        at ipaURL: URL, outputURL: URL, provisioningProfile: Data,
        pkcs12: Data, password: String, options: Options = Options()
    ) throws {
        guard FileManager.default.fileExists(atPath: ipaURL.path), !provisioningProfile.isEmpty, !pkcs12.isEmpty else {
            throw SigningError.inputMissing
        }
        try withPreparedOptions(options) { nativeOptions in
            let work = FileManager.default.temporaryDirectory
                .appendingPathComponent("kagi-native-work-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: work) }
            try FileManager.default.createDirectory(at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let result = try ipaURL.path.withCString { input in
                try outputURL.path.withCString { output in
                    try work.path.withCString { workPath in
                        try password.withCString { pass in
                            try provisioningProfile.withUnsafeBytes { profile in
                                try pkcs12.withUnsafeBytes { p12 in
                                    kagi_native_sign_sign_ipa_pkcs12(
                                        input, output, workPath,
                                        profile.bindMemory(to: UInt8.self).baseAddress, profile.count,
                                        p12.bindMemory(to: UInt8.self).baseAddress, p12.count,
                                        pass, &nativeOptions, nil, nil
                                    )
                                }
                            }
                        }
                    }
                }
            }
            guard result == 0 else { throw SigningError.core(String(cString: kagi_native_sign_last_error())) }
        }
    }

    public func signBundle(
        at appURL: URL, provisioningProfile: Data, pkcs12: Data,
        password: String, options: Options = Options()
    ) throws {
        guard FileManager.default.fileExists(atPath: appURL.path), !provisioningProfile.isEmpty, !pkcs12.isEmpty else {
            throw SigningError.inputMissing
        }
        try withPreparedOptions(options) { nativeOptions in
            let result = try appURL.path.withCString { app in
                try password.withCString { pass in
                    try provisioningProfile.withUnsafeBytes { profile in
                        try pkcs12.withUnsafeBytes { p12 in
                            kagi_native_sign_sign_app_pkcs12(
                                app, profile.bindMemory(to: UInt8.self).baseAddress, profile.count,
                                p12.bindMemory(to: UInt8.self).baseAddress, p12.count,
                                pass, &nativeOptions, nil, nil
                            )
                        }
                    }
                }
            }
            guard result == 0 else { throw SigningError.core(String(cString: kagi_native_sign_last_error())) }
        }
    }

    private func withPreparedOptions<T>(_ source: Options, body: (inout kagi_native_sign_options) throws -> T) throws -> T {
        let fm = FileManager.default
        let configDir = fm.temporaryDirectory.appendingPathComponent("kagi-native-options-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: configDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: configDir) }
        let entitlementFile = try write(source.entitlementsXML, to: configDir.appendingPathComponent("entitlements.plist"))
        let iconFile = try write(source.iconPNG, to: configDir.appendingPathComponent("icon.png"))
        let groups = ownCStringArray(source.appGroups ?? [])
        let tweaks = ownCStringArray(source.tweakPaths)
        defer { groups.release(); tweaks.release() }

        var options = kagi_native_sign_options()
        options.app_groups = groups.pointer
        options.app_group_count = groups.count
        options.manage_app_groups = source.appGroups == nil ? 0 : 1
        options.inject_paths = tweaks.pointer
        options.inject_count = tweaks.count
        options.remove_plugins = source.removePlugins ? 1 : 0
        options.remove_watch = source.removeWatch ? 1 : 0
        options.remove_url_schemes = source.removeURLSchemes ? 1 : 0
        options.file_sharing = source.fileSharing ? 1 : 0
        options.compression_level = max(0, min(9, source.compressionLevel))

        let cStrings: [String?] = [
            source.bundleIdentifier, source.displayName, source.version, source.shortVersion,
            iconFile?.path, entitlementFile?.path, source.hookFrameworkPath, source.minimumOSVersion
        ]
        let allocated: [UnsafeMutablePointer<CChar>?] = cStrings.map { optionalString in
            guard let string = optionalString else { return nil }
            return string.withCString { strdup($0) }
        }
        defer {
            for ptr in allocated {
                if let ptr { free(ptr) }
            }
        }
        options.bundle_id = allocated[0].map { UnsafePointer($0) }
        options.display_name = allocated[1].map { UnsafePointer($0) }
        options.version = allocated[2].map { UnsafePointer($0) }
        options.short_version = allocated[3].map { UnsafePointer($0) }
        options.icon_png_path = allocated[4].map { UnsafePointer($0) }
        options.entitlements_xml_path = allocated[5].map { UnsafePointer($0) }
        options.hook_framework_path = allocated[6].map { UnsafePointer($0) }
        options.min_ios = allocated[7].map { UnsafePointer($0) }
        options.min_ios_override = allocated[7] == nil ? 0 : 1
        return try body(&options)
    }

    private func write(_ data: Data?, to url: URL) throws -> URL? {
        guard let data else { return nil }
        try data.write(to: url, options: .atomic)
        return url
    }

    private struct CStringArray {
        let pointer: UnsafeMutablePointer<UnsafePointer<CChar>?>?
        let count: Int

        func release() {
            guard let pointer else { return }
            for index in 0..<count {
                if let value = pointer[index] { free(UnsafeMutablePointer(mutating: value)) }
            }
            pointer.deallocate()
        }
    }

    private func ownCStringArray(_ values: [String]) -> CStringArray {
        guard !values.isEmpty else { return CStringArray(pointer: nil, count: 0) }
        let storage = UnsafeMutablePointer<UnsafePointer<CChar>?>.allocate(capacity: values.count)
        for (index, value) in values.enumerated() {
            let duplicated: UnsafeMutablePointer<CChar>? = value.withCString { cString in
                strdup(cString)
            }
            storage[index] = duplicated.map { UnsafePointer($0) }
        }
        return CStringArray(pointer: storage, count: values.count)
    }
}
