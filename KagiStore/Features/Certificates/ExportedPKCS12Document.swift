//
//  ExportedPKCS12Document.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import SwiftUI
import UniformTypeIdentifiers

/// Wraps `.p12` bytes for the system share/export surface.
struct ExportedPKCS12Document: FileDocument {
    static var readableContentTypes: [UTType] { [.pkcs12, .data] }
    var data: Data

    init(data: Data) {
        self.data = data
    }

    init(configuration: ReadConfiguration) throws {
        self.data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
