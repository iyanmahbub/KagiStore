//
//  WorkspacePlistDocument.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import CoreFoundation
import Foundation

/// A bounded, typed property-list tree used by the workspace editor.
public indirect enum WorkspacePlistValue: Sendable, Equatable {
    case string(String)
    case boolean(Bool)
    case integer(Int64)
    case unsignedInteger(UInt64)
    case real(Double)
    case date(Date)
    case data(Data)
    case array([WorkspacePlistValue])
    case dictionary([String: WorkspacePlistValue])

    public var isContainer: Bool {
        switch self {
        case .array, .dictionary: true
        case .string, .boolean, .integer, .unsignedInteger, .real, .date, .data: false
        }
    }
}

/// Components distinguish dictionary keys from array indexes, even when a key
/// happens to contain only digits.
public enum WorkspacePlistPathComponent: Sendable, Equatable, Hashable {
    case key(String)
    case index(Int)
}

/// A small, optimistic-concurrency-safe property-list document for the
/// app-owned Files workspace. It never treats plist parsing as signing trust.
public struct WorkspacePlistDocument: Sendable, Equatable {
    public static let maximumEditableBytes = 1_048_576
    private static let maximumDepth = 64
    private static let maximumNodes = 100_000

    public enum DocumentError: Error, Equatable {
        case outsideWorkspace
        case notRegularFile
        case tooLarge
        case invalidPropertyList
        case rootIsNotDictionary
        case complexityLimit
        case invalidPath
        case containerEditNotAllowed
        case valueNotRepresentable
        case fileChanged
        case ioFailure(String)
    }

    public let root: WorkspacePlistValue
    private let originalData: Data
    private let serializedData: Data
    private let propertyListFormat: PropertyListSerialization.PropertyListFormat

    /// Parses XML or binary plist data with a dictionary root. The input is
    /// bounded before Foundation is asked to parse it.
    public init(data: Data) throws {
        guard data.count <= Self.maximumEditableBytes else {
            throw DocumentError.tooLarge
        }
        let object: Any
        var inputFormat = PropertyListSerialization.PropertyListFormat.xml
        do {
            object = try PropertyListSerialization.propertyList(
                from: data, options: [], format: &inputFormat)
        } catch {
            throw DocumentError.invalidPropertyList
        }
        guard object is NSDictionary || object is [String: Any] else {
            throw DocumentError.rootIsNotDictionary
        }
        var nodeCount = 0
        let tree = try Self.convert(object, depth: 0, nodeCount: &nodeCount)
        guard case .dictionary = tree else {
            throw DocumentError.rootIsNotDictionary
        }
        let encoded = try Self.encode(tree, format: inputFormat)
        guard encoded.count <= Self.maximumEditableBytes else {
            throw DocumentError.tooLarge
        }
        root = tree
        originalData = data
        serializedData = encoded
        propertyListFormat = inputFormat
    }

    /// Reads a bounded file only after verifying it is a regular, non-link
    /// file strictly beneath `workspace`.
    public static func load(at url: URL, workspace: URL) throws -> Self {
        try validateLocation(url, workspace: workspace)
        do {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            let data = try handle.read(upToCount: maximumEditableBytes + 1) ?? Data()
            guard data.count <= maximumEditableBytes else {
                throw DocumentError.tooLarge
            }
            return try Self(data: data)
        } catch let error as DocumentError {
            throw error
        } catch {
            throw DocumentError.ioFailure(error.localizedDescription)
        }
    }

    public var propertyListData: Data { serializedData }

    public func value(at path: [WorkspacePlistPathComponent]) throws -> WorkspacePlistValue {
        guard !path.isEmpty else { throw DocumentError.invalidPath }
        return try Self.lookup(root, path: path)
    }

    /// Replaces an existing leaf value and returns a new snapshot. It cannot
    /// add keys, widen the root, or replace a dictionary/array wholesale.
    public func replacingLeaf(
        at path: [WorkspacePlistPathComponent],
        with replacement: WorkspacePlistValue
    ) throws -> Self {
        guard !path.isEmpty else { throw DocumentError.invalidPath }
        guard !replacement.isContainer else {
            throw DocumentError.containerEditNotAllowed
        }
        let updated = try Self.replacing(root, path: path, with: replacement)
        guard case .dictionary = updated else {
            throw DocumentError.rootIsNotDictionary
        }
        let encoded = try Self.encode(updated, format: propertyListFormat)
        guard encoded.count <= Self.maximumEditableBytes else {
            throw DocumentError.tooLarge
        }
        return Self(
            root: updated,
            originalData: originalData,
            serializedData: encoded,
            propertyListFormat: propertyListFormat)
    }

    /// Atomically writes the edited plist only if the file is still byte-for-
    /// byte identical to the snapshot that was opened.
    public func write(to url: URL, workspace: URL) throws {
        try Self.validateLocation(url, workspace: workspace)
        let current: Data
        do {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            current = try handle.read(upToCount: Self.maximumEditableBytes + 1) ?? Data()
        } catch {
            throw DocumentError.ioFailure(error.localizedDescription)
        }
        guard current.count <= Self.maximumEditableBytes,
            current == originalData
        else {
            throw DocumentError.fileChanged
        }

        do {
            try Self.validateLocation(url, workspace: workspace)
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            let latest = try handle.read(upToCount: Self.maximumEditableBytes + 1) ?? Data()
            guard latest.count <= Self.maximumEditableBytes,
                latest == originalData
            else {
                throw DocumentError.fileChanged
            }
            try serializedData.write(to: url, options: [.atomic, .completeFileProtection])
        } catch let error as DocumentError {
            throw error
        } catch {
            throw DocumentError.ioFailure(error.localizedDescription)
        }
    }

    private init(
        root: WorkspacePlistValue, originalData: Data, serializedData: Data,
        propertyListFormat: PropertyListSerialization.PropertyListFormat
    ) {
        self.root = root
        self.originalData = originalData
        self.serializedData = serializedData
        self.propertyListFormat = propertyListFormat
    }

    private static func validateLocation(_ url: URL, workspace: URL) throws {
        guard url.isFileURL, workspace.isFileURL else {
            throw DocumentError.outsideWorkspace
        }
        let rootPath = workspace.standardizedFileURL.resolvingSymlinksInPath().path
        let resolvedPath = url.standardizedFileURL.resolvingSymlinksInPath().path
        guard resolvedPath != rootPath,
            resolvedPath.hasPrefix(rootPath + "/")
        else {
            throw DocumentError.outsideWorkspace
        }
        do {
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true else {
                throw DocumentError.notRegularFile
            }
        } catch let error as DocumentError {
            throw error
        } catch {
            throw DocumentError.ioFailure(error.localizedDescription)
        }
    }

    private static func convert(
        _ value: Any, depth: Int, nodeCount: inout Int
    ) throws -> WorkspacePlistValue {
        nodeCount += 1
        guard depth <= maximumDepth, nodeCount <= maximumNodes else {
            throw DocumentError.complexityLimit
        }
        if let string = value as? String { return .string(string) }
        if let data = value as? Data { return .data(data) }
        if let date = value as? Date { return .date(date) }
        if let number = value as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                return .boolean(number.boolValue)
            }
            let encoding = String(cString: number.objCType)
            if ["C", "S", "I", "L", "Q"].contains(encoding) {
                return .unsignedInteger(number.uint64Value)
            }
            if ["c", "s", "i", "l", "q"].contains(encoding) {
                return .integer(number.int64Value)
            }
            let real = number.doubleValue
            guard real.isFinite else { throw DocumentError.valueNotRepresentable }
            return .real(real)
        }
        if let array = value as? [Any] {
            return .array(try array.map {
                try convert($0, depth: depth + 1, nodeCount: &nodeCount)
            })
        }
        if let dictionary = value as? [String: Any] {
            var converted: [String: WorkspacePlistValue] = [:]
            converted.reserveCapacity(dictionary.count)
            for (key, item) in dictionary {
                converted[key] = try convert(
                    item, depth: depth + 1, nodeCount: &nodeCount)
            }
            return .dictionary(converted)
        }
        throw DocumentError.valueNotRepresentable
    }

    private static func lookup(
        _ value: WorkspacePlistValue,
        path: [WorkspacePlistPathComponent]
    ) throws -> WorkspacePlistValue {
        guard let first = path.first else { return value }
        let rest = Array(path.dropFirst())
        switch (value, first) {
        case let (.dictionary(dictionary), .key(key)):
            guard let child = dictionary[key] else { throw DocumentError.invalidPath }
            return try lookup(child, path: rest)
        case let (.array(array), .index(index)):
            guard array.indices.contains(index) else { throw DocumentError.invalidPath }
            return try lookup(array[index], path: rest)
        default:
            throw DocumentError.invalidPath
        }
    }

    private static func replacing(
        _ value: WorkspacePlistValue,
        path: [WorkspacePlistPathComponent],
        with replacement: WorkspacePlistValue
    ) throws -> WorkspacePlistValue {
        guard let first = path.first else { return replacement }
        let rest = Array(path.dropFirst())
        switch (value, first) {
        case let (.dictionary(dictionary), .key(key)):
            guard let child = dictionary[key] else { throw DocumentError.invalidPath }
            var updated = dictionary
            updated[key] = try replacing(child, path: rest, with: replacement)
            return .dictionary(updated)
        case let (.array(array), .index(index)):
            guard array.indices.contains(index) else { throw DocumentError.invalidPath }
            var updated = array
            updated[index] = try replacing(array[index], path: rest, with: replacement)
            return .array(updated)
        default:
            throw DocumentError.invalidPath
        }
    }

    private static func encode(
        _ value: WorkspacePlistValue,
        format: PropertyListSerialization.PropertyListFormat
    ) throws -> Data {
        do {
            return try PropertyListSerialization.data(
                fromPropertyList: foundationValue(value), format: format, options: 0)
        } catch {
            throw DocumentError.valueNotRepresentable
        }
    }

    private static func foundationValue(_ value: WorkspacePlistValue) -> Any {
        switch value {
        case .string(let string): string
        case .boolean(let boolean): NSNumber(value: boolean)
        case .integer(let integer): NSNumber(value: integer)
        case .unsignedInteger(let integer): NSNumber(value: integer)
        case .real(let real): NSNumber(value: real)
        case .date(let date): date
        case .data(let data): data
        case .array(let values): values.map(foundationValue)
        case .dictionary(let values): values.mapValues(foundationValue)
        }
    }
}
