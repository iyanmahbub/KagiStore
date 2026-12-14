// Copyright (c) KagiStore. All rights reserved.

import Foundation
import Storage

extension LibraryView {
    func prepareIPAExport(for app: StoredLibraryApp) {
        guard let archiveURL = app.resolvedArchiveURL,
              FileManager.default.fileExists(atPath: archiveURL.path) else {
            statusMessage = "The signed IPA is no longer available in Library storage."
            return
        }
        ipaExportDocument = ExportedIPADocument(sourceURL: archiveURL)
        let cleanName = app.name
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanVersion = app.version
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let exportName = cleanName.isEmpty ? "App" : cleanName
        let exportVersion = cleanVersion.isEmpty ? "Unknown" : cleanVersion
        ipaExportFilename = "\(exportName) \(exportVersion).ipa"
        showingIPAExporter = true
    }
}
