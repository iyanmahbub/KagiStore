// Copyright (c) KagiStore. All rights reserved.

import Foundation

/// Stable file-workspace categories inferred from an extension or filename.
public enum WorkspaceFileCategory: String, CaseIterable, Sendable {
    case archive
    case tweak
    case certificate
    case profile
    case pairing
    case backup
    case saveData
    case document
    case other

    public static func classify(fileExtension: String) -> Self {
        switch fileExtension.trimmingCharacters(in: CharacterSet(charactersIn: "."))
            .lowercased() {
        case "ipa", "deb", "zip": .archive
        case "dylib", "tweak": .tweak
        case "p12", "pfx", "cer", "crt": .certificate
        case "mobileprovision", "provisionprofile": .profile
        case "rppairing", "gpx": .pairing
        case "kgbackup": .backup
        case "sav", "srm", "dat", "sqlite": .saveData
        case "plist", "json", "txt", "log", "md": .document
        default: .other
        }
    }
}
