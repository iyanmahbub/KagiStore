// Copyright (c) KagiStore. All rights reserved.

import Foundation

/// Locating the payload bundle inside an unpacked archive.
///
/// Six call sites across signing, tweak injection, cloning, OTA install, and the virtual
/// sandbox all needed "the first `.app` inside `Payload/`". Keeping the rule here means the
/// extension check and the directory listing are written once.
public extension URL {
    /// The first `Payload/*.app` bundle inside an unpacked archive directory.
    ///
    /// Case-insensitive on the extension because unpacked archives are not consistent about
    /// `.app` versus `.APP`, and returns `nil` when the directory is missing, unreadable, or
    /// contains no bundle.
    func firstPayloadAppBundle(fileManager: FileManager = .default) -> URL? {
        let payload = appendingPathComponent("Payload", isDirectory: true)
        let contents = try? fileManager.contentsOfDirectory(
            at: payload,
            includingPropertiesForKeys: nil
        )
        return contents?.first { $0.pathExtension.lowercased() == "app" }
    }
}
