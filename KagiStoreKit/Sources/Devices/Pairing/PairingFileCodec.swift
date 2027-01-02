//
//  PairingFileCodec.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Reading and writing pairing files in the two shapes people actually have.
///
/// A lockdown pairing record is a plist. Apple's tooling saves it as a binary
/// plist named `*.mobiledevicepairing`; other tools save the same dictionary as
/// XML named `*.plist`. The two are the same record with different containers,
/// so the codec decides by bytes and only uses the file name to pick the
/// extension it writes back — never to decide whether a file is readable.
///
/// The `HostID` matters beyond parsing: it is the identity of the *host* half of
/// the pairing. When a device is paired again, the device half stays valid but
/// the host half does not, and a store that keeps the old file will fail every
/// session with an opaque error. `PairingFileStore` therefore drops records whose
/// host identity is known to have changed, and says which ones it dropped.
public enum PairingFileCodec {
    /// The container a pairing file is saved in.
    public enum Format: String, Sendable, Equatable, CaseIterable, Codable {
        case mobiledevicepairing
        case plist

        /// The extension this codec writes.
        public var fileExtension: String { rawValue }

        /// Picks the format from a file name. Unknown or missing extensions
        /// default to `.mobiledevicepairing`, which is what iOS and the tooling
        /// this interoperates with produce.
        public static func inferred(fromFileName fileName: String?) -> Format {
            guard let fileName else { return .mobiledevicepairing }
            let ext = (fileName as NSString).pathExtension.lowercased()
            return ext == Format.plist.rawValue ? .plist : .mobiledevicepairing
        }
    }

    /// A decoded record, plus how it was stored.
    public struct Decoded: Sendable, Equatable {
        public let record: PairingRecord
        public let format: Format
        /// True when the bytes were a binary plist.
        public let isBinary: Bool
        /// The `HostID` from the payload, when the record carries one.
        public let hostID: String?

        public var summary: String {
            let container = isBinary ? "binary" : "XML"
            return "\(record.deviceName) · \(record.format.rawValue) · \(container) "
                + "\(format.fileExtension)"
        }
    }

    /// Why a pairing file could not be read.
    public enum Failure: Error, LocalizedError, Equatable {
        case empty
        case tooLarge(Int)
        case notAPlist(String)
        case notADictionary
        case invalidRecord(String)

        public var errorDescription: String? {
            switch self {
            case .empty:
                return "The pairing file is empty."
            case .tooLarge(let limit):
                return "The pairing file exceeds the \(limit)-byte import limit."
            case .notAPlist(let detail):
                return "The pairing file is not a property list: \(detail)"
            case .notADictionary:
                return "The pairing file's root object is not a dictionary."
            case .invalidRecord(let detail):
                return "The pairing file is missing something it needs: \(detail)"
            }
        }
    }

    /// Reads a pairing file from disk or from data handed in by a share sheet.
    public static func decode(_ data: Data, fileName: String? = nil) throws -> Decoded {
        guard !data.isEmpty else { throw Failure.empty }
        guard data.count <= PairingRecord.maximumImportSize else {
            throw Failure.tooLarge(PairingRecord.maximumImportSize)
        }
        let isBinary = data.starts(with: Data("bplist".utf8))
        guard isBinary || data.starts(with: Data("<?xml".utf8)) || data.first == UInt8(ascii: "<")
        else {
            // Neither a binary plist header nor XML: `PropertyListSerialization`
            // would read some of these as an old-style plist, and guessing is
            // how a certificate file gets imported as a pairing record.
            throw Failure.notAPlist("the header is neither a binary plist nor XML")
        }
        let object: Any
        do {
            object = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        } catch {
            throw Failure.notAPlist(error.localizedDescription)
        }
        guard let dictionary = object as? [String: Any] else {
            throw Failure.notADictionary
        }
        do {
            try PairingFileValidator.validate(dictionary)
        } catch {
            throw Failure.invalidRecord(String(describing: error))
        }
        let record: PairingRecord
        do {
            record = try PairingRecord.importPlist(data)
        } catch {
            throw Failure.invalidRecord(error.localizedDescription)
        }
        return Decoded(
            record: record,
            format: Format.inferred(fromFileName: fileName),
            isBinary: isBinary,
            hostID: dictionary["HostID"] as? String)
    }

    /// Writes the record in the requested container. `PairingRecord` owns the
    /// plist encoding, so the codec only decides which extension the bytes are
    /// saved under.
    public static func encode(
        _ record: PairingRecord, format: Format = .mobiledevicepairing
    ) throws -> Data {
        let data: Data
        do {
            data = try record.exportPlist()
        } catch {
            throw Failure.invalidRecord(error.localizedDescription)
        }
        guard data.count <= PairingRecord.maximumImportSize else {
            throw Failure.tooLarge(PairingRecord.maximumImportSize)
        }
        return data
    }

    /// A file name for an export, using the requested extension.
    public static func fileName(for record: PairingRecord, format: Format) -> String {
        let base = (record.exportFileName as NSString).deletingPathExtension
        return "\(base).\(format.fileExtension)"
    }
}

/// Pairing files on disk, one per device, with stale host halves dropped.
///
/// A store is a directory of `*.mobiledevicepairing` files named after the
/// device UDID. Loading is deliberately forgiving in one direction only: a
/// record whose bytes cannot be read is dropped with its reason, and a record
/// whose host half is known to have been replaced is dropped too — but nothing
/// is dropped for being merely unfamiliar.
public struct PairingFileStore: Sendable {
    /// A record that was on disk and is not usable.
    public struct Dropped: Sendable, Equatable {
        public enum Reason: Sendable, Equatable {
            /// The bytes are not a pairing plist at all.
            case unreadable(String)
            /// The file's `HostID` is not the host identity this install has
            /// been pairing with; the device half was replaced.
            case invalidHostID(found: String, expected: String)
            /// The file is larger than a pairing record may be.
            case tooLarge

            public var summary: String {
                switch self {
                case .unreadable(let detail): return "unreadable: \(detail)"
                case .invalidHostID(let found, let expected):
                    return "host identity changed from \(expected) to \(found)"
                case .tooLarge: return "larger than a pairing record may be"
                }
            }
        }

        public let udid: String
        public let fileName: String
        public let reason: Reason
    }

    /// What a load found.
    public struct LoadResult: Sendable, Equatable {
        /// Usable records, sorted by device name then UDID.
        public let records: [PairingRecord]
        /// Files that were left alone, with why.
        public let dropped: [Dropped]

        public var isEmpty: Bool { records.isEmpty }
    }

    /// The directory holding the files.
    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    /// The file a device's record is stored in.
    public func fileURL(forUDID udid: String) -> URL {
        let safe = udid.filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
        return directory.appendingPathComponent(
            "\(safe.isEmpty ? "unknown" : safe).\(PairingFileCodec.Format.mobiledevicepairing.fileExtension)")
    }

    /// Writes a record, replacing anything already stored for the device.
    @discardableResult
    public func save(
        _ record: PairingRecord, format: PairingFileCodec.Format = .mobiledevicepairing
    ) throws -> URL {
        let data = try PairingFileCodec.encode(record, format: format)
        let url = fileURL(forUDID: record.deviceUDID)
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
        return url
    }

    /// Reads every pairing file, dropping the ones that cannot be used.
    ///
    /// - Parameter expectedHostIDs: the host identity this install paired with,
    ///   per device UDID. A file whose `HostID` differs is stale and is dropped;
    ///   a device with no expectation is loaded as-is.
    public func load(expectedHostIDs: [String: String] = [:]) -> LoadResult {
        let manager = FileManager.default
        guard
            let names = try? manager.contentsOfDirectory(atPath: directory.path)
        else {
            return LoadResult(records: [], dropped: [])
        }
        var records: [PairingRecord] = []
        var dropped: [Dropped] = []
        for name in names.sorted() {
            let ext = (name as NSString).pathExtension.lowercased()
            guard ext == "mobiledevicepairing" || ext == "plist" else { continue }
            let url = directory.appendingPathComponent(name)
            let data: Data
            do {
                data = try Data(contentsOf: url)
            } catch {
                let udid = (name as NSString).deletingPathExtension
                dropped.append(
                    Dropped(
                        udid: udid, fileName: name,
                        reason: .unreadable(error.localizedDescription)))
                continue
            }
            if data.count > PairingRecord.maximumImportSize {
                let udid = (name as NSString).deletingPathExtension
                dropped.append(Dropped(udid: udid, fileName: name, reason: .tooLarge))
                continue
            }
            let decoded: PairingFileCodec.Decoded
            do {
                decoded = try PairingFileCodec.decode(data, fileName: name)
            } catch {
                let udid = (name as NSString).deletingPathExtension
                let detail =
                    (error as? PairingFileCodec.Failure)?.errorDescription
                    ?? error.localizedDescription
                dropped.append(
                    Dropped(udid: udid, fileName: name, reason: .unreadable(detail)))
                continue
            }
            let udid = decoded.record.deviceUDID
            if let expected = expectedHostIDs[udid], let found = decoded.hostID, found != expected {
                dropped.append(
                    Dropped(
                        udid: udid, fileName: name,
                        reason: .invalidHostID(found: found, expected: expected)))
                continue
            }
            records.append(decoded.record)
        }
        return LoadResult(
            records: records.sorted {
                $0.deviceName == $1.deviceName
                    ? $0.deviceUDID < $1.deviceUDID : $0.deviceName < $1.deviceName
            },
            dropped: dropped)
    }

    /// Removes a device's stored record.
    public func remove(udid: String) throws {
        let url = fileURL(forUDID: udid)
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        try FileManager.default.removeItem(at: url)
    }

    /// The host identity stored for a device, if the file is readable.
    public func hostID(forUDID udid: String) -> String? {
        let url = fileURL(forUDID: udid)
        guard let data = try? Data(contentsOf: url),
            let decoded = try? PairingFileCodec.decode(data, fileName: url.lastPathComponent)
        else { return nil }
        return decoded.hostID
    }
}
