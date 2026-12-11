// Copyright (c) KagiStore. All rights reserved.

import Foundation
import SwiftUI
import UIKit

enum LibraryFileFolder: String, CaseIterable, Identifiable {
    case downloads
    case inbox
    case signed
    case tweaks
    case certificates
    case profiles
    case pairing
    case backups
    case roms
    case external

    var id: String { rawValue }

    var title: String {
        switch self {
        case .downloads: "Downloads"
        case .inbox: "Unsigned Archives"
        case .signed: "Signed IPAs"
        case .tweaks: "Tweaks"
        case .certificates: "Certificates"
        case .profiles: "Profiles"
        case .pairing: "Pairing & GPX"
        case .backups: "Backups"
        case .roms: "ROMs & Documents"
        case .external: "External Folder"
        }
    }

    @MainActor
    func url(container: AppContainer) -> URL {
        let fileManager = FileManager.default
        let documents = fileManager.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? fileManager.temporaryDirectory
        let support = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? documents
        return switch self {
        case .downloads:
            documents.appendingPathComponent("Imports", isDirectory: true)
        case .inbox:
            container.importedArchivesDirectory
        case .signed:
            container.signedArchivesDirectory
        case .tweaks:
            container.tweakVaultDirectory
        case .certificates:
            documents.appendingPathComponent("Certificates", isDirectory: true)
        case .profiles:
            documents.appendingPathComponent("Profiles", isDirectory: true)
        case .pairing:
            container.pairingFilesDirectory
        case .backups:
            support.appendingPathComponent("KagiStore", isDirectory: true)
                .appendingPathComponent("Backups", isDirectory: true)
        case .roms:
            documents.appendingPathComponent("ROMs", isDirectory: true)
        case .external:
            documents.appendingPathComponent("External", isDirectory: true)
        }
    }
}

enum LibraryFileSort: String, CaseIterable, Identifiable {
    case name, modified, size, kind

    var id: String { rawValue }
    var title: String {
        switch self {
        case .name: "Name"
        case .modified: "Date Modified"
        case .size: "Size"
        case .kind: "Kind"
        }
    }
}

enum LibraryFileLayout: String, CaseIterable, Identifiable {
    case grid
    case list
    var id: String { rawValue }
}

enum LibraryFileTypeFilter: String, CaseIterable, Identifiable {
    case all
    case ipa
    case deb
    case archives
    case other

    var id: String { rawValue }
    var title: String { rawValue == "ipa" ? "IPAs" : rawValue.capitalized }

    func matches(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        return switch self {
        case .all: true
        case .ipa: ["ipa", "tipa"].contains(ext)
        case .deb: ext == "deb"
        case .archives: ["zip", "ipa", "tipa", "deb"].contains(ext)
        case .other: !["zip", "ipa", "tipa", "deb"].contains(ext)
        }
    }
}

struct LibraryActivitySheet: UIViewControllerRepresentable {
    let items: [URL]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
