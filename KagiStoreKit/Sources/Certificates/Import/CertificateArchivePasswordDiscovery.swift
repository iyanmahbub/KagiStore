//
//  CertificateArchivePasswordDiscovery.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Finds a PKCS#12 password only in deliberately named text sidecars or README-style files.
public enum CertificateArchivePasswordDiscovery {
    private static let maximumSidecarBytes = 64 * 1_024
    private static let maximumPasswordLength = 256

    public static func discover(in files: [URL]) -> String? {
        let candidates =
            files
            .filter { ["txt", "md", "text"].contains($0.pathExtension.lowercased()) }
            .sorted { priority(for: $0) < priority(for: $1) }

        for file in candidates {
            guard priority(for: file) < 3,
                let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                values.isRegularFile == true,
                let size = values.fileSize,
                size > 0, size <= maximumSidecarBytes,
                let data = try? Data(contentsOf: file),
                let text = String(data: data, encoding: .utf8),
                let password = password(in: text, allowBareValue: priority(for: file) == 0)
            else {
                continue
            }
            return password
        }
        return nil
    }

    private static func priority(for file: URL) -> Int {
        let name = file.deletingPathExtension().lastPathComponent
            .lowercased()
            .replacingOccurrences(of: "_", with: "-")
        if ["cert", "password", "p12-password", "certificate-password", "pkcs12-password"].contains(name) {
            return 0
        }
        if ["readme", "credentials", "certificate-info"].contains(name) { return 1 }
        return 3
    }

    private static func password(in text: String, allowBareValue: Bool) -> String? {
        for line in text.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            let value: String
            if allowBareValue, !trimmed.isEmpty, !trimmed.contains(":") && !trimmed.contains("=") {
                value = trimmed
            } else {
                guard let separator = trimmed.firstIndex(where: { $0 == ":" || $0 == "=" }) else { continue }
                let key = trimmed[..<separator]
                    .lowercased()
                    .filter { $0.isLetter || $0.isNumber }
                guard ["password", "p12password", "pkcs12password", "certificatepassword"].contains(key) else {
                    continue
                }
                value = String(trimmed[trimmed.index(after: separator)...])
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
            let cleaned = value.trimmingCharacters(in: CharacterSet(charactersIn: "`'\" "))
            guard !cleaned.isEmpty, cleaned.count <= maximumPasswordLength else { continue }
            return cleaned
        }
        return nil
    }
}
