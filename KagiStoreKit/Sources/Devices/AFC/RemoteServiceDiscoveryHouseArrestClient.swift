//
//  RemoteServiceDiscoveryHouseArrestClient.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
#if canImport(Network)
    import Network

    /// Bounded House Arrest + AFC container access for an authenticated RSD route.
    /// The caller must have explicit user intent; this client never enumerates
    /// unrelated app containers and only visits the selected bundle identifier.
    public enum RemoteServiceDiscoveryHouseArrestClient {
        public enum ClientError: Error, LocalizedError, Equatable, Sendable {
            case wrongService
            case invalidBundleIdentifier
            case invalidArchive
            case malformedResponse
            case deviceRejected(String)
            case unsupportedFileType(String)
            case tooManyFiles
            case fileTooLarge(String)
            case totalTooLarge
            case unsafePath(String)

            public var errorDescription: String? {
                switch self {
                case .wrongService: "The device did not advertise the House Arrest service."
                case .invalidBundleIdentifier: "The selected app bundle identifier is invalid."
                case .invalidArchive: "The app-data archive is invalid or belongs to another app."
                case .malformedResponse: "The device returned a malformed House Arrest or AFC response."
                case .deviceRejected(let detail): "The device refused app-container access: \(detail)"
                case .unsupportedFileType(let path): "The app container contains an unsupported file type: \(path)"
                case .tooManyFiles: "The app container exceeds the app-data file-count limit."
                case .fileTooLarge(let path): "The app-data file exceeds the per-file limit: \(path)"
                case .totalTooLarge: "The app-data container exceeds the total archive limit."
                case .unsafePath(let path): "The app-data archive contains an unsafe path: \(path)"
                }
            }
        }

        public static let serviceName = "com.apple.mobile.house_arrest"
        public static let maximumFiles = 20_000
        public static let maximumFileBytes: UInt64 = 512 * 1_024 * 1_024
        public static let maximumTotalBytes: UInt64 = 2 * 1_024 * 1_024 * 1_024
        public static let transferChunkSize = 1 * 1_024 * 1_024
        private static let manifestName = "KagiStoreAppDataManifest.json"

        private struct Manifest: Codable {
            let schemaVersion: Int
            let bundleIdentifier: String
            let access: AppDataAccess
            let createdAt: Date
            let includedPaths: [String]
        }

        /// Vends only the requested app container, copies allowed roots to a
        /// private staging directory, and writes a CRC-checked ZIP archive.
        private struct PreparedArchive {
            let manifest: Manifest
            let stagingURL: URL
        }

        private static func prepareArchive(
            bundleIdentifier: String, archiveURL: URL
        ) throws -> PreparedArchive {
            try validateBundleIdentifier(bundleIdentifier)
            let values = try archiveURL.resourceValues(
                forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard archiveURL.isFileURL, values.isRegularFile == true,
                values.isSymbolicLink != true, let size = values.fileSize,
                size > 0, size <= Int(maximumTotalBytes)
            else { throw ClientError.invalidArchive }

            let reader = try FileBackedZipArchiveReader(contentsOf: archiveURL)
            guard reader.entries.count >= 2,
                reader.entries.count <= maximumFiles + 1
            else { throw ClientError.invalidArchive }
            var expandedBytes: Int64 = 0
            for entry in reader.entries {
                guard !entry.isDirectory, !entry.isSymbolicLink,
                    entry.uncompressedSize >= 0
                else { throw ClientError.invalidArchive }
                let (next, overflow) = expandedBytes.addingReportingOverflow(
                    entry.uncompressedSize)
                guard !overflow,
                    next <= Int64(maximumTotalBytes) + 1_048_576
                else { throw ClientError.totalTooLarge }
                expandedBytes = next
            }

            let staging = FileManager.default.temporaryDirectory
                .appendingPathComponent(
                    "KagiStore-AppData-Verify-\(UUID().uuidString)",
                    isDirectory: true)
            do {
                try reader.extract(
                    prefix: "", to: staging,
                    limits: ArchiveExtractionLimits(
                        maximumEntryCount: Int64(maximumFiles + 1),
                        maximumEntryBytes: Int64(maximumFileBytes),
                        maximumTotalBytes: Int64(maximumTotalBytes) + 1_048_576,
                        minimumFreeBytes: 64 * 1_024 * 1_024))
                let manifestURL = staging.appendingPathComponent(manifestName)
                let manifestValues = try manifestURL.resourceValues(
                    forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
                guard manifestValues.isRegularFile == true,
                    manifestValues.isSymbolicLink != true,
                    let manifestSize = manifestValues.fileSize,
                    manifestSize > 0, manifestSize <= 1_048_576
                else { throw ClientError.invalidArchive }
                let manifest = try JSONDecoder().decode(
                    Manifest.self, from: Data(contentsOf: manifestURL))
                guard manifest.schemaVersion == 1,
                    manifest.bundleIdentifier == bundleIdentifier,
                    !manifest.includedPaths.isEmpty,
                    manifest.includedPaths.count <= maximumFiles,
                    manifest.includedPaths.allSatisfy({
                        $0.split(separator: "/").count <= 32
                    })
                else { throw ClientError.invalidArchive }

                let partition = AppDataBackupRules.partition(
                    manifest.includedPaths, access: manifest.access)
                let declaredPaths = Set(manifest.includedPaths)
                let archiveNames = Set(reader.entries.map(\.name))
                guard partition.rejected.isEmpty, partition.skipped.isEmpty,
                    partition.included.count == manifest.includedPaths.count,
                    declaredPaths == Set(partition.included),
                    declaredPaths.count == manifest.includedPaths.count,
                    archiveNames.count == reader.entries.count,
                    archiveNames == declaredPaths.union([manifestName])
                else { throw ClientError.invalidArchive }

                for path in manifest.includedPaths {
                    let fileURL = staging.appendingPathComponent(path)
                    let fileValues = try fileURL.resourceValues(
                        forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
                    guard fileValues.isRegularFile == true,
                        fileValues.isSymbolicLink != true,
                        let fileSize = fileValues.fileSize, fileSize >= 0,
                        fileSize <= Int(maximumFileBytes)
                    else { throw ClientError.invalidArchive }
                }
                return PreparedArchive(manifest: manifest, stagingURL: staging)
            } catch {
                try? FileManager.default.removeItem(at: staging)
                throw error
            }
        }

        public static func validateArchive(
            bundleIdentifier: String, archiveURL: URL
        ) throws -> (access: AppDataAccess, paths: [String]) {
            let prepared = try prepareArchive(
                bundleIdentifier: bundleIdentifier, archiveURL: archiveURL)
            defer { try? FileManager.default.removeItem(at: prepared.stagingURL) }
            return (prepared.manifest.access, prepared.manifest.includedPaths.sorted())
        }

        public static func archive(
            bundleIdentifier: String,
            access: AppDataAccess,
            to archiveURL: URL,
            using session: RemoteServiceDiscoveryNetworkSession,
            escrowBag: Data? = nil
        ) async throws -> [String] {
            try validateBundleIdentifier(bundleIdentifier)
            try await session.validateRoute()
            let stream = try await vend(bundleIdentifier: bundleIdentifier, session: session, escrowBag: escrowBag)
            defer { stream.close() }
            let afc = ExchangeSession(stream: stream)

            let staging = FileManager.default.temporaryDirectory
                .appendingPathComponent("KagiStore-AppData-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: staging) }

            let budget = CopyBudget()
            let availableRoots = Set(try await readDirectory("/", afc: afc))
            for root in access.roots where availableRoots.contains(root) {
                let localRoot = staging.appendingPathComponent(root, isDirectory: true)
                try FileManager.default.createDirectory(at: localRoot, withIntermediateDirectories: true)
                try await copyRemoteDirectory(
                    "/" + root, to: localRoot, access: access, afc: afc,
                    budget: budget, depth: 0)
            }
            let paths = await budget.snapshot()
            guard !paths.isEmpty else { throw ClientError.invalidArchive }
            let manifest = Manifest(
                schemaVersion: 1, bundleIdentifier: bundleIdentifier,
                access: access, createdAt: Date(), includedPaths: paths.sorted())
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            try encoder.encode(manifest).write(
                to: staging.appendingPathComponent(manifestName), options: .atomic)

            var writer = ZipArchiveWriter()
            try writer.addDirectory(staging)
            try writer.write(to: archiveURL)
            try await session.validateRoute()
            return paths.sorted()
        }

        /// Restores a previously validated archive into the selected app's
        /// House Arrest container. The app must already be installed.
        /// Restores a previously validated archive into the selected app's
        /// House Arrest container. The app must already be installed.
        public static func restore(
            bundleIdentifier: String,
            from archiveURL: URL,
            using session: RemoteServiceDiscoveryNetworkSession,
            escrowBag: Data? = nil
        ) async throws -> [String] {
            let prepared = try prepareArchive(
                bundleIdentifier: bundleIdentifier, archiveURL: archiveURL)
            defer { try? FileManager.default.removeItem(at: prepared.stagingURL) }
            try await session.validateRoute()
            let stream = try await vend(
                bundleIdentifier: bundleIdentifier, session: session, escrowBag: escrowBag)
            defer { stream.close() }
            let afc = ExchangeSession(stream: stream)
            for path in prepared.manifest.includedPaths.sorted() {
                let local = prepared.stagingURL.appendingPathComponent(path)
                try await createRemoteParents(for: path, afc: afc)
                try await writeRemoteFile(local, to: "/" + path, afc: afc)
            }
            try await session.validateRoute()
            return prepared.manifest.includedPaths.sorted()
        }

        private static func vend(
            bundleIdentifier: String,
            session: RemoteServiceDiscoveryNetworkSession,
            escrowBag: Data?
        ) async throws -> NetworkAFCStreamConnection {
            let plan: RemoteServiceDiscoveryConnectionPlan
            do { plan = try session.connectionPlan(for: serviceName) } catch { throw ClientError.wrongService }
            guard plan.kind == .lockdownCheckin else { throw ClientError.wrongService }
            let stream =
                try await RemoteServiceDiscoveryNetworkServiceConnector
                .connectLockdownService(using: plan, escrowBag: escrowBag)
            do {
                let service = RemoteServiceDiscoveryPlistService(stream: stream)
                let response = try await service.sendReceive([
                    "Command": "VendContainer",
                    "Identifier": bundleIdentifier,
                ])
                guard response["Status"] as? String == "Complete" else {
                    throw ClientError.deviceRejected(
                        (response["Error"] as? String) ?? "House Arrest did not vend the app container.")
                }
                try await plan.validateRoute()
                return stream
            } catch {
                stream.close()
                throw error
            }
        }

        private static func copyRemoteDirectory(
            _ remotePath: String,
            to localDirectory: URL,
            access: AppDataAccess,
            afc: ExchangeSession,
            budget: CopyBudget,
            depth: Int
        ) async throws {
            guard depth <= 32 else { throw ClientError.unsafePath(remotePath) }
            try await budget.visitDirectory()
            let names = try await readDirectory(remotePath, afc: afc)
            for name in names where name != "." && name != ".." {
                guard !name.contains("/"), !name.contains("\\"),
                    !name.unicodeScalars.contains(where: {
                        CharacterSet.controlCharacters.contains($0)
                    })
                else { throw ClientError.unsafePath(name) }
                let remote = remotePath == "/" ? "/\(name)" : "\(remotePath)/\(name)"
                let relative = remote.hasPrefix("/") ? String(remote.dropFirst()) : remote
                guard let safe = AppDataBackupRules.normalise(relative) else {
                    throw ClientError.unsafePath(relative)
                }
                if AppDataBackupRules.isSkipped(safe) { continue }
                guard AppDataBackupRules.includes(safe, access: access) else {
                    throw ClientError.unsafePath(relative)
                }
                let info = try await fileInfo(remote, afc: afc)
                switch info.kind {
                case "S_IFDIR":
                    let child = localDirectory.appendingPathComponent(name, isDirectory: true)
                    try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
                    try await copyRemoteDirectory(
                        remote, to: child, access: access,
                        afc: afc, budget: budget, depth: depth + 1)
                case "S_IFREG":
                    guard info.size <= maximumFileBytes else { throw ClientError.fileTooLarge(safe) }
                    try await budget.reserve(path: safe, bytes: info.size)
                    let destination = localDirectory.appendingPathComponent(name)
                    try await readRemoteFile(remote, size: info.size, to: destination, afc: afc)
                default:
                    throw ClientError.unsupportedFileType(safe)
                }
            }
        }

        private actor CopyBudget {
            private var paths: [String] = []
            private var total: UInt64 = 0
            private var directoryCount = 0

            func visitDirectory() throws {
                guard directoryCount < maximumFiles else {
                    throw ClientError.tooManyFiles
                }
                directoryCount += 1
            }

            func reserve(path: String, bytes: UInt64) throws {
                guard paths.count < maximumFiles else { throw ClientError.tooManyFiles }
                guard bytes <= maximumFileBytes else { throw ClientError.fileTooLarge(path) }
                let (next, overflow) = total.addingReportingOverflow(bytes)
                guard !overflow, next <= maximumTotalBytes else {
                    throw ClientError.totalTooLarge
                }
                paths.append(path)
                total = next
            }

            func snapshot() -> [String] { paths }
        }

        private struct FileInfo { let kind: String; let size: UInt64 }

        private static func fileInfo(
            _ path: String, afc: ExchangeSession
        ) async throws -> FileInfo {
            let packet = try await afc.exchange(.getFileInfo, payload: AFCPacketCodec.nullTerminatedString(path))
            guard packet.operation == AFCPacketOperation.data.rawValue else {
                throw ClientError.malformedResponse
            }
            let fields = packet.payload.split(separator: 0, omittingEmptySubsequences: true).map {
                String(decoding: $0, as: UTF8.self)
            }
            guard fields.count >= 2, fields.count.isMultiple(of: 2),
                let typeIndex = fields.firstIndex(of: "st_ifmt"),
                typeIndex + 1 < fields.count,
                let sizeIndex = fields.firstIndex(of: "st_size"),
                sizeIndex + 1 < fields.count,
                let size = UInt64(fields[sizeIndex + 1])
            else { throw ClientError.malformedResponse }
            return FileInfo(kind: fields[typeIndex + 1], size: size)
        }

        private static func readDirectory(
            _ path: String, afc: ExchangeSession
        ) async throws -> [String] {
            let packet = try await afc.exchange(.readDirectory, payload: AFCPacketCodec.nullTerminatedString(path))
            guard packet.operation == AFCPacketOperation.data.rawValue else {
                throw ClientError.malformedResponse
            }
            let names = packet.payload.split(
                separator: 0, omittingEmptySubsequences: true
            ).map {
                String(decoding: $0, as: UTF8.self)
            }
            guard names.count <= maximumFiles,
                names.allSatisfy({ !$0.isEmpty && $0.utf8.count <= 255 })
            else { throw ClientError.tooManyFiles }
            return names
        }

        private static func readRemoteFile(
            _ path: String, size: UInt64, to destination: URL,
            afc: ExchangeSession
        ) async throws {
            var openPayload = AFCPacketCodec.littleEndian(1)
            openPayload.append(AFCPacketCodec.nullTerminatedString(path))
            let opened = try await afc.exchange(.fileOpen, payload: openPayload)
            guard opened.operation == AFCPacketOperation.fileOpenResponse.rawValue,
                let handle = AFCPacketCodec.uint64(in: opened.payload)
            else { throw ClientError.malformedResponse }
            let output = try FileHandle(forWritingTo: createEmptyFile(destination))
            defer { try? output.close() }
            do {
                var remaining = size
                while remaining > 0 {
                    let amount = min(UInt64(transferChunkSize), remaining)
                    var payload = AFCPacketCodec.littleEndian(handle)
                    payload.append(AFCPacketCodec.littleEndian(amount))
                    let response = try await afc.exchange(.fileRead, payload: payload)
                    guard response.operation == AFCPacketOperation.data.rawValue,
                        !response.payload.isEmpty,
                        UInt64(response.payload.count) <= remaining
                    else { throw ClientError.malformedResponse }
                    try output.write(contentsOf: response.payload)
                    remaining -= UInt64(response.payload.count)
                }
                try await closeRemoteFile(handle, afc: afc)
            } catch {
                try? await closeRemoteFile(handle, afc: afc)
                try? FileManager.default.removeItem(at: destination)
                throw error
            }
        }

        private static func writeRemoteFile(
            _ source: URL, to path: String,
            afc: ExchangeSession
        ) async throws {
            let temporaryPath = path + ".kagistore-" + UUID().uuidString + ".tmp"
            var openPayload = AFCPacketCodec.littleEndian(4)
            openPayload.append(AFCPacketCodec.nullTerminatedString(temporaryPath))
            let opened = try await afc.exchange(.fileOpen, payload: openPayload)
            guard opened.operation == AFCPacketOperation.fileOpenResponse.rawValue,
                let handle = AFCPacketCodec.uint64(in: opened.payload)
            else { throw ClientError.malformedResponse }
            let input = try FileHandle(forReadingFrom: source)
            defer { try? input.close() }
            do {
                while let chunk = try input.read(upToCount: transferChunkSize), !chunk.isEmpty {
                    var payload = AFCPacketCodec.littleEndian(handle)
                    payload.append(chunk)
                    try validateStatus(
                        try await afc.exchange(.fileWrite, payload: payload))
                }
                try await closeRemoteFile(handle, afc: afc)
                var renamePayload = AFCPacketCodec.nullTerminatedString(temporaryPath)
                renamePayload.append(AFCPacketCodec.nullTerminatedString(path))
                try validateStatus(
                    try await afc.exchange(.renamePath, payload: renamePayload))
            } catch {
                try? await closeRemoteFile(handle, afc: afc)
                try? await removeRemotePath(temporaryPath, afc: afc)
                throw error
            }
        }

        private static func removeRemotePath(
            _ path: String, afc: ExchangeSession
        ) async throws {
            try validateStatus(
                try await afc.exchange(
                    .removePath, payload: AFCPacketCodec.nullTerminatedString(path)))
        }

        private static func createRemoteParents(
            for path: String, afc: ExchangeSession
        ) async throws {
            for parent in AppDataBackupRules.parents(of: path) {
                let remoteParent = "/" + parent
                let payload = AFCPacketCodec.nullTerminatedString(remoteParent)
                do {
                    try validateStatus(try await afc.exchange(.makeDirectory, payload: payload))
                } catch {
                    // AFC reports an existing directory as a non-zero status;
                    // verify its type rather than treating every failure as success.
                    let info = try await fileInfo(remoteParent, afc: afc)
                    guard info.kind == "S_IFDIR" else { throw error }
                }
            }
        }

        private static func createEmptyFile(_ url: URL) throws -> URL {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if FileManager.default.fileExists(atPath: url.path) {
                try FileManager.default.removeItem(at: url)
            }
            guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
                throw ClientError.invalidArchive
            }
            return url
        }

        private static func closeRemoteFile(
            _ handle: UInt64, afc: ExchangeSession
        ) async throws {
            try validateStatus(
                try await afc.exchange(.fileClose, payload: AFCPacketCodec.littleEndian(handle)))
        }

        private static func validateStatus(_ packet: AFCPacket) throws {
            guard packet.operation == AFCPacketOperation.status.rawValue,
                let status = AFCPacketCodec.uint64(in: packet.payload)
            else { throw ClientError.malformedResponse }
            guard status == 0 else { throw ClientError.deviceRejected("AFC status \(status).") }
        }

        private actor ExchangeSession {
            private let stream: any AFCStreamConnection
            private var packetNumber: UInt64 = 0

            init(stream: any AFCStreamConnection) {
                self.stream = stream
            }

            func exchange(_ operation: AFCPacketOperation, payload: Data) async throws -> AFCPacket {
                let number = packetNumber
                packetNumber &+= 1
                let request = try AFCPacketCodec.encode(
                    AFCPacket(packetNumber: number, operation: operation.rawValue, payload: payload))
                try await stream.send(request)
                let header = try await stream.receive(count: AFCPacketCodec.headerLength)
                let length = try AFCPacketCodec.packetLength(inHeader: header)
                var bytes = header
                if length > AFCPacketCodec.headerLength {
                    bytes.append(try await stream.receive(count: length - AFCPacketCodec.headerLength))
                }
                let response = try AFCPacketCodec.decode(bytes)
                guard response.packetNumber == number else { throw ClientError.malformedResponse }
                return response
            }
        }

        private static func validateBundleIdentifier(_ value: String) throws {
            guard BundleIdentifierPolicy.isValid(value) else {
                throw ClientError.invalidBundleIdentifier
            }
        }
    }
#endif
