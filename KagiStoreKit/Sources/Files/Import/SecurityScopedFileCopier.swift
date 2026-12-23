//
//  SecurityScopedFileCopier.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Copies user-selected or shared files into app-owned persistent staging before imports begin.
public enum SecurityScopedFileCopier {
    public enum CopyError: LocalizedError, Equatable {
        case notLocalFile
        case missingOrUnreadable
        case notRegularFile
        case exceedsMaximumSize
        case coordinationFailed(String)
        case stagingFailed(String)

        public var errorDescription: String? {
            switch self {
            case .notLocalFile: "Choose a local file from Files or download it before importing."
            case .missingOrUnreadable: "KagiStore could not read this file. Download it in Files and retry."
            case .notRegularFile: "Only regular files and supported tweak bundles can be imported."
            case .exceedsMaximumSize: "This file exceeds KagiStore's import size limit."
            case .coordinationFailed(let detail):
                "The file provider could not prepare this file. Download it and retry. Details: \(detail)"
            case .stagingFailed(let detail): "KagiStore could not stage the imported file: \(detail)"
            }
        }
    }

    /// App Support/KagiStore/IncomingImports is shared by every host-app import path.
    public static func applicationSupportDirectory(
        fileManager: FileManager = .default,
        baseDirectory: URL? = nil
    ) throws -> URL {
        guard
            let support = baseDirectory
                ?? fileManager.urls(
                    for: .applicationSupportDirectory,
                    in: .userDomainMask
                ).first
        else {
            let error = CopyError.stagingFailed("Application Support is unavailable.")
            logFailure("support-directory", error: error)
            throw error
        }
        let directory = support.appendingPathComponent("KagiStore/IncomingImports", isDirectory: true)
        do {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            logFailure("support-directory-create", error: error)
            throw CopyError.stagingFailed(error.localizedDescription)
        }
        return directory
    }

    /// Resolves file-provider coordination, copies into a unique temporary file, then atomically renames it.
    public static func copy(
        from source: URL,
        to directory: URL,
        preferredName: String? = nil,
        maximumSize: Int64? = nil,
        fileManager: FileManager = .default
    ) throws -> URL {
        guard source.isFileURL else {
            logFailure("source-url", error: CopyError.notLocalFile)
            throw CopyError.notLocalFile
        }
        let hasScope = source.startAccessingSecurityScopedResource()
        defer { if hasScope { source.stopAccessingSecurityScopedResource() } }
        do {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            logFailure("destination-create", error: error)
            throw CopyError.stagingFailed(error.localizedDescription)
        }

        if (try? source.resourceValues(forKeys: [.isUbiquitousItemKey]).isUbiquitousItem) == true {
            do {
                try fileManager.startDownloadingUbiquitousItem(at: source)
            } catch {
                logFailure("icloud-download", error: error)
                throw CopyError.coordinationFailed(Self.errorDetail(error))
            }
        }
        let safeName = URL(fileURLWithPath: preferredName ?? source.lastPathComponent).lastPathComponent
        let destination = directory.appendingPathComponent("\(UUID().uuidString)-\(safeName)")
        let temporary = directory.appendingPathComponent(".\(UUID().uuidString).importing")
        try coordinatedCopy(
            from: source,
            temporary: temporary,
            destination: destination,
            maximumSize: maximumSize,
            fileManager: fileManager
        )
        return destination
    }

    private static func coordinatedCopy(
        from source: URL,
        temporary: URL,
        destination: URL,
        maximumSize: Int64?,
        fileManager: FileManager
    ) throws {
        var coordinationError: NSError?
        var copyError: (any Error)?
        let coordinator = NSFileCoordinator(filePresenter: nil)
        coordinator.coordinate(readingItemAt: source, options: [], error: &coordinationError) { readableURL in
            do {
                try copyCoordinatedItem(
                    from: readableURL,
                    temporary: temporary,
                    destination: destination,
                    maximumSize: maximumSize,
                    fileManager: fileManager
                )
            } catch {
                copyError = error
            }
        }
        if let coordinationError {
            try? fileManager.removeItem(at: temporary)
            logFailure("file-coordination", error: coordinationError)
            throw CopyError.coordinationFailed(Self.errorDetail(coordinationError))
        }
        if let copyError {
            try? fileManager.removeItem(at: temporary)
            logFailure("copy", error: copyError)
            if let copyError = copyError as? CopyError { throw copyError }
            throw CopyError.stagingFailed(copyError.localizedDescription)
        }
    }

    private static func copyCoordinatedItem(
        from source: URL,
        temporary: URL,
        destination: URL,
        maximumSize: Int64?,
        fileManager: FileManager
    ) throws {
        let values = try source.resourceValues(
            forKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey]
        )
        let isSupportedPackage =
            values.isDirectory == true
            && ["app", "framework", "bundle", "appex"].contains(source.pathExtension.lowercased())
        guard values.isSymbolicLink != true, values.isRegularFile == true || isSupportedPackage else {
            throw CopyError.notRegularFile
        }
        let sourceSize =
            isSupportedPackage
            ? try directoryFileSize(source, fileManager: fileManager)
            : Int64(values.fileSize ?? 0)
        if let maximumSize, sourceSize > maximumSize { throw CopyError.exceedsMaximumSize }
        try fileManager.copyItem(at: source, to: temporary)
        if let maximumSize {
            let copiedSize =
                isSupportedPackage
                ? try directoryFileSize(temporary, fileManager: fileManager)
                : Int64(try temporary.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
            guard copiedSize <= maximumSize else { throw CopyError.exceedsMaximumSize }
        }
        try fileManager.moveItem(at: temporary, to: destination)
    }

    private static func directoryFileSize(_ directory: URL, fileManager: FileManager) throws -> Int64 {
        guard
            let enumerator = fileManager.enumerator(
                at: directory,
                includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey],
                options: []
            )
        else { throw CopyError.missingOrUnreadable }
        var total: Int64 = 0
        while let item = enumerator.nextObject() as? URL {
            let values = try item.resourceValues(
                forKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey]
            )
            guard values.isSymbolicLink != true,
                values.isRegularFile == true || values.isDirectory == true
            else {
                throw CopyError.notRegularFile
            }
            if values.isRegularFile == true, let fileSize = values.fileSize {
                let (next, overflow) = total.addingReportingOverflow(Int64(fileSize))
                guard !overflow else { throw CopyError.exceedsMaximumSize }
                total = next
            }
        }
        return total
    }

    static func errorDetail(_ error: any Error) -> String {
        let nsError = error as NSError
        let posix = nsError.domain == NSPOSIXErrorDomain ? "POSIX errno \(nsError.code): " : ""
        let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? NSError
        let underlyingDetail =
            underlying.map {
                " Underlying error: \($0.domain) code \($0.code): \($0.localizedDescription)"
            } ?? ""
        return "\(posix)\(nsError.localizedDescription)\(underlyingDetail)"
    }

    private static func logFailure(_ stage: String, error: any Error) {
        StoreLog.shared.error(
            "import",
            "file staging failed at \(stage): \(error.localizedDescription)")
    }
}
