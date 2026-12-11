// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreArchives
import KagiStoreMachO
import KagiStoreNetwork
import Signing
import Storage
import SwiftData

extension AppSelfTestChecks {
    static func runAdHocSigningProbe(in appBundleURL: URL) throws {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: appBundleURL, withIntermediateDirectories: true)
        guard let sourceExecutable = Bundle.main.executableURL else {
            throw SelfTestError.failed("The running app executable is unavailable for the signing probe.")
        }
        let executableName = "KagiSigningProbe"
        let executableURL = appBundleURL.appendingPathComponent(executableName)
        try fileManager.copyItem(at: sourceExecutable, to: executableURL)
        let info: [String: Any] = [
            "CFBundleIdentifier": "com.kagistore.selftest.signing",
            "CFBundleName": "Kagi Signing Probe",
            "CFBundleExecutable": executableName,
            "CFBundleShortVersionString": "1.0",
            "CFBundleVersion": "1"
        ]
        let infoData = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try infoData.write(to: appBundleURL.appendingPathComponent("Info.plist"), options: .atomic)

        let signed = NativeZsignExecutor().signBundle(
            appPath: appBundleURL.path,
            provisionPath: "",
            p12Path: "",
            p12Password: "",
            entitlementsPath: "",
            customIdentifier: "com.kagistore.selftest.signing",
            customDisplayName: "Kagi Signing Probe",
            customVersion: "1.0",
            adhoc: true,
            removeProvision: true
        )
        guard signed else {
            throw SelfTestError.failed("Standard native ZSign could not ad-hoc sign the isolated test app bundle.")
        }
        let resourcesURL = appBundleURL
            .appendingPathComponent("_CodeSignature", isDirectory: true)
            .appendingPathComponent("CodeResources")
        guard fileManager.fileExists(atPath: resourcesURL.path),
              hasCodeSignatureLoadCommand(try Data(contentsOf: executableURL)) else {
            throw SelfTestError.failed("The ad-hoc pass did not create CodeResources and LC_CODE_SIGNATURE.")
        }
    }

    private static func hasCodeSignatureLoadCommand(_ data: Data) -> Bool {
        guard data.count >= 32,
              littleEndianUInt32(data, at: 0) == 0xFEEDFACF,
              let commandCount = littleEndianUInt32(data, at: 16),
              let commandBytes = littleEndianUInt32(data, at: 20) else {
            return false
        }
        let commandEnd = 32 + Int(commandBytes)
        guard commandEnd <= data.count else { return false }
        var cursor = 32
        for _ in 0..<commandCount {
            guard cursor + 8 <= commandEnd,
                  let command = littleEndianUInt32(data, at: cursor),
                  let size = littleEndianUInt32(data, at: cursor + 4),
                  size >= 8,
                  cursor + Int(size) <= commandEnd else {
                return false
            }
            if command == 0x1D { return true }
            cursor += Int(size)
        }
        return false
    }

    private static func littleEndianUInt32(_ data: Data, at offset: Int) -> UInt32? {
        guard offset >= 0, offset + 4 <= data.count else { return nil }
        return UInt32(data[offset])
            | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16)
            | (UInt32(data[offset + 3]) << 24)
    }

    enum SelfTestError: LocalizedError {
        case failed(String)

        var errorDescription: String? {
            switch self {
            case .failed(let message): message
            }
        }
    }
}
