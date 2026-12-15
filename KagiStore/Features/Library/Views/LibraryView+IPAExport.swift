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
        ipaExportFilename = IPAExportFilename.make(name: app.name, version: app.version)
        showingIPAExporter = true
    }
}
