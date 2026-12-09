// Copyright (c) KagiStore. All rights reserved.

import Foundation
import SwiftUI
import UIKit

enum LibraryFileFolder: String, CaseIterable, Identifiable {
    case inbox
    case signed
    case tweaks
    case certificates
    case backups

    var id: String { rawValue }

    var title: String {
        switch self {
        case .inbox: "Inbox"
        case .signed: "Signed IPAs"
        case .tweaks: "Tweaks"
        case .certificates: "Certificates"
        case .backups: "Backups"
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
        case .inbox: container.importedArchivesDirectory
        case .signed: container.signedArchivesDirectory
        case .tweaks: container.tweakVaultDirectory
        case .certificates:
            documents.appendingPathComponent("Certificates", isDirectory: true)
        case .backups:
            support.appendingPathComponent("KagiStore", isDirectory: true)
                .appendingPathComponent("Backups", isDirectory: true)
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
        case .ipa: ext == "ipa"
        case .deb: ext == "deb"
        case .archives: ["zip", "ipa", "deb"].contains(ext)
        case .other: !["zip", "ipa", "deb"].contains(ext)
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
