//
//  EscapeScanner.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import CryptoKit

/// Scans a package's binaries for sandbox-escape signatures: known
/// byte needles, raw syscall sites, and encrypted slices that could
/// not be read. Findings are diagnostics — the scanner never blocks a
/// signing run by itself.
public enum EscapeScanner {
    public struct Target {
        public let url: URL
        public let label: String

        public init(url: URL, label: String) {
            self.url = url
            self.label = label
        }
    }

    public struct Progress: Sendable {
        public let done: Int
        public let total: Int
    }

    public enum Scope: String, CaseIterable, Sendable {
        case all, libraries, apps
    }

    private static let _maxLocations = 3

    /// Scans every Mach-O under each target. Trusted fingerprints are
    /// skipped slice-by-slice; an all-trusted binary counts as allowed.
    public static func scan(
        _ targets: [Target],
        scope: Scope,
        rawSyscalls: Bool,
        trusted: Set<EscapeFingerprint> = [],
        progress: @escaping @Sendable (Progress) -> Void = { _ in }
    ) throws -> EscapeReport {
        let binaries = targets.flatMap { target in
            _binaries(under: target.url).compactMap { url -> (URL, String, EscapeBinaryReport.Kind)? in
                let kind = _kind(of: url)
                let isApp = kind == .app || kind == .appExtension
                guard scope == .all || (scope == .apps) == isApp else {
                    return nil
                }
                return (url, _label(for: url, in: target), kind)
            }
        }

        let trustedSizes = Set(trusted.map(\.size))
        var reports: [EscapeBinaryReport] = []
        var allowed = 0

        for (index, (url, path, kind)) in binaries.enumerated() {
            try Task.checkCancellation()
            progress(Progress(done: index, total: binaries.count))

            switch _scanBinary(
                url, path: path, kind: kind,
                rawSyscalls: rawSyscalls,
                trusted: trusted,
                trustedSizes: trustedSizes)
            {
            case .allowed: allowed += 1
            case .report(let report): reports.append(report)
            case .clean: break
            }
        }
        progress(Progress(done: binaries.count, total: binaries.count))

        return EscapeReport(
            scanned: binaries.count, allowed: allowed,
            binaries: reports)
    }

    /// Content fingerprints of one binary — the pin that survives
    /// re-signing but changes with any code or data edit.
    public static func fingerprints(of url: URL) -> [EscapeFingerprint] {
        guard let file = try? Data(contentsOf: url, options: .alwaysMapped) else {
            return []
        }
        return file.withUnsafeBytes { _fingerprints($0) }
    }

    // MARK: Discovery

    private static func _binaries(under root: URL) -> [URL] {
        var isDirectory: ObjCBool = false
        guard
            FileManager.default.fileExists(
                atPath: root.path,
                isDirectory: &isDirectory)
        else {
            return []
        }
        guard isDirectory.boolValue else {
            return _isMachO(root) ? [root] : []
        }

        let keys: [URLResourceKey] = [.isRegularFileKey]
        guard
            let walker = FileManager.default.enumerator(
                at: root, includingPropertiesForKeys: keys)
        else { return [] }

        return walker.compactMap { item in
            guard
                let url = item as? URL,
                (try? url.resourceValues(forKeys: Set(keys)))?.isRegularFile == true,
                _isMachO(url)
            else { return nil }
            return url
        }
    }

    /// Header bytes, not extensions: code loads from any file name.
    private static func _isMachO(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return false
        }
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: 4), head.count == 4 else {
            return false
        }
        let magic = head.withUnsafeBytes {
            $0.loadUnaligned(as: UInt32.self)
        }
        return [0xfeedfacf, 0xbebafeca, 0xbfbafeca].contains(magic)
    }

    private static func _kind(of url: URL) -> EscapeBinaryReport.Kind {
        let bundle = url.deletingLastPathComponent()
        let bundleType = bundle.pathExtension.lowercased()

        let executable = NSDictionary(contentsOf: bundle.appendingPathComponent("Info.plist"))?["CFBundleExecutable"] as? String
        if ["app", "appex"].contains(bundleType), executable == url.lastPathComponent {
            return bundleType == "appex" ? .appExtension : .app
        }
        if bundleType == "framework" { return .framework }

        switch url.pathExtension.lowercased() {
        case "dylib", "so": return .library
        case "": return .helper
        default: return .disguised
        }
    }

    private static func _label(for url: URL, in target: Target) -> String {
        let root = target.url.standardizedFileURL.path
        let path = url.standardizedFileURL.path
        let relative =
            path.hasPrefix(root + "/")
            ? String(path.dropFirst(root.count + 1))
            : url.lastPathComponent
        guard !target.label.isEmpty else { return relative }
        return relative.isEmpty || path == root
            ? target.label
            : "\(target.label)/\(relative)"
    }

    // MARK: Binary

    private enum _Outcome {
        case clean, allowed
        case report(EscapeBinaryReport)
    }

    private static func _scanBinary(
        _ url: URL,
        path: String,
        kind: EscapeBinaryReport.Kind,
        rawSyscalls: Bool,
        trusted: Set<EscapeFingerprint>,
        trustedSizes: Set<Int>
    ) -> _Outcome {
        guard let file = try? Data(contentsOf: url, options: .alwaysMapped) else {
            return .clean
        }

        return file.withUnsafeBytes { bytes -> _Outcome in
            var details: [EscapeRule: [String]] = [:]
            var encrypted = false
            var scannedSlices = 0
            var trustedSlices = 0

            for slice in EscapeImage.slices(in: bytes) {
                guard let image = EscapeImage(bytes: bytes, slice: slice) else {
                    continue
                }
                scannedSlices += 1

                if let ranges = _contentRanges(image, bytes: bytes),
                    trustedSizes.contains(_size(ranges)),
                    trusted.contains(_fingerprint(ranges, bytes: bytes))
                {
                    trustedSlices += 1
                    continue
                }
                encrypted = encrypted || image.encrypted

                // Whole slice, so nothing hides outside declared sections.
                let matches = _needles.matches(
                    in: bytes, range: slice,
                    place: image.place(of:))
                for match in matches.sorted(by: {
                    $0.place == "__LINKEDIT" && $1.place != "__LINKEDIT"
                }) {
                    let line =
                        match.place == "__LINKEDIT"
                        ? "Imports \(match.needle)"
                        : "Mentions \(match.needle) in \(match.place)"
                    details[match.rule, default: []].append(line)
                }
                // Slices share code; one summary is enough.
                if rawSyscalls, details[.rawSyscalls] == nil,
                    let summary = _syscalls(in: image, bytes: bytes)
                {
                    details[.rawSyscalls] = [summary]
                }
            }

            if scannedSlices > 0, trustedSlices == scannedSlices {
                return .allowed
            }

            let findings = (EscapeRule.all + [.rawSyscalls]).compactMap { rule in
                details[rule].map { lines in
                    EscapeFinding(
                        rule: rule,
                        details: lines.reduce(into: []) {
                            if !$0.contains($1) { $0.append($1) }
                        })
                }
            }
            guard !findings.isEmpty || encrypted else { return .clean }

            return .report(
                EscapeBinaryReport(
                    path: path,
                    kind: kind,
                    findings: findings,
                    encrypted: encrypted,
                    fingerprints: findings.isEmpty ? [] : _fingerprints(bytes)
                ))
        }
    }

    private static let _svcMask: UInt32 = 0xffe0001f
    private static let _svc: UInt32 = 0xd4000001
    private static let _svc80: UInt32 = 0xd4001001

    /// Counts `svc #0x80` instructions across every executable
    /// segment — all executable bytes, because code can sit outside
    /// code sections.
    private static func _syscalls(
        in image: EscapeImage,
        bytes: UnsafeRawBufferPointer
    ) -> String? {
        var count = 0
        var locations: [String] = []

        for segment in image.segments where segment.executable {
            let start = max(segment.range.lowerBound, image.commandsEnd)
            let first = start + (4 - (start - image.slice.lowerBound) % 4) % 4
            for offset in stride(
                from: first,
                to: segment.range.upperBound - 3, by: 4)
            {
                let word = bytes.loadUnaligned(
                    fromByteOffset: offset,
                    as: UInt32.self)
                guard word & _svcMask == _svc else { continue }
                // The kernel ignores the immediate: outside code only
                // `svc #0x80` counts, so data does not match.
                guard word == _svc80 || image.isCode(offset) else { continue }

                count += 1
                guard locations.count < _maxLocations,
                    let address = image.address(of: offset)
                else { continue }
                let hex = "0x" + String(address, radix: 16)
                locations.append(
                    image.symbol(at: address, in: bytes)
                        .map { "\(hex) (\($0))" } ?? hex)
            }
        }

        guard count > 0 else { return nil }
        return "\(count) found: \(locations.joined(separator: ", "))"
    }

    // MARK: Fingerprints

    private static func _fingerprints(
        _ bytes: UnsafeRawBufferPointer
    ) -> [EscapeFingerprint] {
        var fingerprints: [EscapeFingerprint] = []
        for slice in EscapeImage.slices(in: bytes) {
            guard
                let image = EscapeImage(bytes: bytes, slice: slice),
                let ranges = _contentRanges(image, bytes: bytes)
            else { return [] }
            fingerprints.append(_fingerprint(ranges, bytes: bytes))
        }
        return fingerprints
    }

    /// All but the header and `__LINKEDIT`, which signing rewrites;
    /// nil if the header padding isn't empty.
    private static func _contentRanges(
        _ image: EscapeImage,
        bytes: UnsafeRawBufferPointer
    ) -> [Range<Int>]? {
        guard let firstSection = image.sections.map(\.range.lowerBound).min(),
            firstSection >= image.commandsEnd
        else { return nil }
        guard bytes[image.commandsEnd..<firstSection].allSatisfy({ $0 == 0 })
        else { return nil }

        return image.segments.filter { $0.name != "__LINKEDIT" }.map { segment in
            segment.range.contains(firstSection)
                ? firstSection..<segment.range.upperBound
                : segment.range
        }
    }

    private static func _size(_ ranges: [Range<Int>]) -> Int {
        ranges.reduce(0) { $0 + $1.count }
    }

    private static func _fingerprint(
        _ ranges: [Range<Int>],
        bytes: UnsafeRawBufferPointer
    ) -> EscapeFingerprint {
        var hasher = SHA256()
        for range in ranges {
            hasher.process(bytes[range])
        }
        let digest = hasher.finalize().map {
            String(format: "%02x", $0)
        }.joined()
        return EscapeFingerprint(size: _size(ranges), digest: digest)
    }

    // MARK: Needles

    private static let _needles = NeedleSet(rules: EscapeRule.all)
}

/// One pass for all needles, indexed by their first two bytes.
private struct NeedleSet: Sendable {
    struct Match {
        let rule: EscapeRule
        let needle: String
        let place: String
    }

    private let _entries: [(rule: EscapeRule, needle: String, bytes: [UInt8])]
    private let _buckets: [UInt16: [Int]]
    private let _bitmap: [UInt64]

    init(rules: [EscapeRule]) {
        let entries = rules.flatMap { rule in
            rule.needles.map { (rule, $0, Array($0.utf8)) }
        }
        var buckets: [UInt16: [Int]] = [:]
        var bitmap = [UInt64](repeating: 0, count: 1024)
        for (index, entry) in entries.enumerated() {
            let key = UInt16(entry.2[0]) | UInt16(entry.2[1]) << 8
            buckets[key, default: []].append(index)
            bitmap[Int(key >> 6)] |= 1 << (key & 63)
        }
        _entries = entries
        _buckets = buckets
        _bitmap = bitmap
    }

    func matches(
        in bytes: UnsafeRawBufferPointer,
        range: Range<Int>,
        place: (Int) -> String
    ) -> [Match] {
        guard range.count > 1,
            let base = bytes.baseAddress?.assumingMemoryBound(to: UInt8.self)
        else { return [] }

        var found: [Match] = []
        var seen = Set<String>()
        var position = range.lowerBound
        let end = range.upperBound - 1

        while position < end {
            let key = UInt16(base[position]) | UInt16(base[position + 1]) << 8
            if _bitmap[Int(key >> 6)] & (1 << (key & 63)) != 0,
                let candidates = _buckets[key]
            {
                for index in candidates {
                    let entry = _entries[index]
                    guard entry.bytes.count <= range.upperBound - position,
                        matches(entry.bytes, in: base, at: position)
                    else { continue }

                    let location = place(position)
                    if seen.insert("\(index)|\(location)").inserted {
                        found.append(
                            Match(
                                rule: entry.rule,
                                needle: entry.needle,
                                place: location))
                    }
                }
            }
            position += 1
        }

        return found
    }

    private func matches(
        _ needle: [UInt8],
        in base: UnsafePointer<UInt8>,
        at position: Int
    ) -> Bool {
        for (offset, byte) in needle.enumerated()
        where base[position + offset] != byte {
            return false
        }
        return true
    }
}
