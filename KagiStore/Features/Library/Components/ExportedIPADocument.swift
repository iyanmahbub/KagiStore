// Copyright (c) KagiStore. All rights reserved.

import Foundation
import SwiftUI
import UniformTypeIdentifiers

/// Streams a signed IPA from the Library archive store into the Files export destination.
struct ExportedIPADocument: FileDocument {
    static var readableContentTypes: [UTType] { [UTType(filenameExtension: "ipa") ?? .data, .data] }

    let sourceURL: URL

    init(sourceURL: URL) {
        self.sourceURL = sourceURL
    }

    init(configuration: ReadConfiguration) throws {
        throw CocoaError(.fileReadUnsupportedScheme)
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        try FileWrapper(url: sourceURL, options: [])
    }
}
