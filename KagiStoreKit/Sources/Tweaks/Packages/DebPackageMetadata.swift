//
//  DebPackageMetadata.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//

import Foundation

/// Parsed control metadata from an imported Debian package. This is descriptive
/// metadata only: it never executes maintainer scripts or installs system files.
public struct DebPackageMetadata: Sendable, Equatable, Identifiable {
    public struct Constraint: Sendable, Equatable {
        public enum Relation: String, Sendable, Equatable {
            case lessThan = "<<"
            case lessThanOrEqual = "<="
            case equal = "="
            case greaterThanOrEqual = ">="
            case greaterThan = ">>"
        }

        public let relation: Relation
        public let version: String

        public func accepts(_ candidate: String) -> Bool {
            let order = DebianVersion.compare(candidate, version)
            switch relation {
            case .lessThan: return order < 0
            case .lessThanOrEqual: return order <= 0
            case .equal: return order == 0
            case .greaterThanOrEqual: return order >= 0
            case .greaterThan: return order > 0
            }
        }
    }

    public struct Alternative: Sendable, Equatable {
        public let package: String
        public let constraint: Constraint?
        public let architectureQualifier: String?
    }

    public struct Clause: Sendable, Equatable {
        public let alternatives: [Alternative]
    }

    public let package: String
    public let version: String
    public let architecture: String?
    public let depends: [Clause]
    public let preDepends: [Clause]
    public let conflicts: [Clause]
    public let provides: Set<String>

    public var id: String { package }

    public init(
        package: String, version: String, architecture: String? = nil,
        depends: [Clause] = [], preDepends: [Clause] = [],
        conflicts: [Clause] = [], provides: Set<String> = []
    ) {
        self.package = package
        self.version = version
        self.architecture = architecture
        self.depends = depends
        self.preDepends = preDepends
        self.conflicts = conflicts
        self.provides = provides
    }

    public enum MetadataError: Error, Equatable {
        case missingControl
        case malformedField(String)
        case missingRequiredField(String)
        case malformedDependency(String)
        case invalidPackageName(String)
    }

    /// Reads the control member from a .deb without extracting or executing
    /// package contents. Only bounded ar/tar readers are used.
    public static func read(from archive: Data, maximumControlBytes: Int = 2 * 1_024 * 1_024) throws -> Self {
        let members = try DebArchive.arMembers(archive)
        guard let controlMember = members.first(where: { $0.name.hasPrefix("control.tar") }) else {
            throw MetadataError.missingControl
        }
        let tar = try DebArchive.decompress(
            controlMember.content, name: controlMember.name,
            maximumOutputBytes: maximumControlBytes)
        let entries = try DebArchive.tarEntries(
            tar, maximumEntryCount: 10_000, maximumOutputBytes: maximumControlBytes)
        guard let control = entries.first(where: {
            !$0.isDirectory && !$0.isSymlink && ($0.path == "./control" || $0.path == "control")
        }) else {
            throw MetadataError.missingControl
        }
        guard control.data.count <= maximumControlBytes,
            let text = String(data: control.data, encoding: .utf8)
        else { throw MetadataError.malformedField("control") }
        return try parse(control: text)
    }

    public static func parse(control: String) throws -> Self {
        var fields: [String: String] = [:]
        var previousKey: String?
        for rawLine in control.components(separatedBy: .newlines) {
            if rawLine.isEmpty { continue }
            if rawLine.first == " " || rawLine.first == "\t" {
                guard let key = previousKey else { throw MetadataError.malformedField(rawLine) }
                fields[key, default: ""] += "\n" + rawLine.trimmingCharacters(in: .whitespaces)
                continue
            }
            guard let separator = rawLine.firstIndex(of: ":") else {
                throw MetadataError.malformedField(rawLine)
            }
            let key = rawLine[..<separator].lowercased()
            guard !key.isEmpty else { throw MetadataError.malformedField(rawLine) }
            fields[key] = rawLine[rawLine.index(after: separator)...]
                .trimmingCharacters(in: .whitespaces)
            previousKey = key
        }

        guard let package = fields["package"], isValidPackageName(package) else {
            throw MetadataError.missingRequiredField("Package")
        }
        guard let version = fields["version"], !version.isEmpty, version.utf8.count <= 256 else {
            throw MetadataError.missingRequiredField("Version")
        }
        let architecture = fields["architecture"]
        return Self(
            package: package,
            version: version,
            architecture: architecture,
            depends: try parseClauses(fields["depends"]),
            preDepends: try parseClauses(fields["pre-depends"]),
            conflicts: try parseClauses(fields["conflicts"]),
            provides: try parseProvides(fields["provides"]))
    }

    private static func parseProvides(_ raw: String?) throws -> Set<String> {
        guard let raw, !raw.isEmpty else { return [] }
        return Set(try splitTopLevel(raw, separator: ",").map { item in
            let name = item.trimmingCharacters(in: .whitespaces)
            guard isValidPackageName(name) else { throw MetadataError.malformedDependency(item) }
            return name
        })
    }

    private static func parseClauses(_ raw: String?) throws -> [Clause] {
        guard let raw, !raw.isEmpty else { return [] }
        return try splitTopLevel(raw, separator: ",").map { clauseText in
            let alternatives = try splitTopLevel(clauseText, separator: "|").map { rawAlternative -> Alternative in
                var text = rawAlternative.trimmingCharacters(in: .whitespaces)
                // Architecture restrictions and build profiles are retained as
                // unsupported qualifiers rather than silently misinterpreted.
                if let range = text.range(of: #"<[^>]*>"#, options: .regularExpression) {
                    text.removeSubrange(range)
                }
                if let range = text.range(of: # "\\[[^\\]]*\\]" #, options: .regularExpression) {
                    text.removeSubrange(range)
                }
                text = text.trimmingCharacters(in: .whitespaces)
                var constraint: Constraint?
                if let open = text.firstIndex(of: "(") {
                    guard let close = text[open...].firstIndex(of: ")") else {
                        throw MetadataError.malformedDependency(rawAlternative)
                    }
                    let body = text[text.index(after: open)..<close]
                        .trimmingCharacters(in: .whitespaces)
                        .split(whereSeparator: { $0.isWhitespace })
                    guard body.count == 2, let relation = Constraint.Relation(rawValue: String(body[0])) else {
                        throw MetadataError.malformedDependency(rawAlternative)
                    }
                    let version = String(body[1])
                    guard !version.isEmpty, version.utf8.count <= 256 else {
                        throw MetadataError.malformedDependency(rawAlternative)
                    }
                    constraint = Constraint(relation: relation, version: version)
                    text = String(text[..<open]).trimmingCharacters(in: .whitespaces)
                }
                let pieces = text.split(separator: ":", maxSplits: 1).map(String.init)
                let name = pieces[0]
                guard isValidPackageName(name), pieces.count <= 2 else {
                    throw MetadataError.invalidPackageName(name)
                }
                let qualifier = pieces.count == 2 ? pieces[1] : nil
                if let qualifier, !["any", "native", "amd64", "arm64", "armhf", "i386", "all"].contains(qualifier) {
                    throw MetadataError.malformedDependency(rawAlternative)
                }
                return Alternative(package: name, constraint: constraint, architectureQualifier: qualifier)
            }
            guard !alternatives.isEmpty else { throw MetadataError.malformedDependency(clauseText) }
            return Clause(alternatives: alternatives)
        }
    }

    private static func splitTopLevel(_ value: String, separator: Character) throws -> [String] {
        var result: [String] = []
        var depth = 0
        var start = value.startIndex
        for index in value.indices {
            switch value[index] {
            case "(": depth += 1
            case ")":
                depth -= 1
                if depth < 0 { throw MetadataError.malformedDependency(value) }
            default: break
            }
            if value[index] == separator && depth == 0 {
                let part = String(value[start..<index]).trimmingCharacters(in: .whitespaces)
                guard !part.isEmpty else { throw MetadataError.malformedDependency(value) }
                result.append(part)
                start = value.index(after: index)
            }
        }
        guard depth == 0 else { throw MetadataError.malformedDependency(value) }
        let tail = String(value[start...]).trimmingCharacters(in: .whitespaces)
        guard !tail.isEmpty else { throw MetadataError.malformedDependency(value) }
        result.append(tail)
        return result
    }

    private static func isValidPackageName(_ value: String) -> Bool {
        guard !value.isEmpty, value.utf8.count <= 128 else { return false }
        return value.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0)
                || (97...122).contains($0) || [43, 45, 46].contains($0)
        }
    }
}

/// A conservative dependency result for a user-selected set of .deb packages.
/// Unselected dependencies are reported, never downloaded from an implicit
/// repository or executed as maintainer scripts.
public enum DebDependencyResolver {
    public struct Finding: Sendable, Equatable, Identifiable {
        public enum Kind: String, Sendable, Equatable, Hashable {
            case missingDependency
            case conflict
            case dependencyCycle
            case duplicatePackage
        }
        public let id: String
        public let kind: Kind
        public let message: String
    }

    public struct Result: Sendable, Equatable {
        public let installationOrder: [String]
        public let findings: [Finding]
        public var canProceed: Bool { findings.isEmpty }
    }

    public static func resolve(_ packages: [DebPackageMetadata]) -> Result {
        var byName: [String: DebPackageMetadata] = [:]
        var findings: [Finding] = []
        for package in packages.sorted(by: { $0.package < $1.package }) {
            if byName[package.package] != nil {
                findings.append(Finding(
                    id: "duplicate:\(package.package)", kind: .duplicatePackage,
                    message: "More than one selected package provides \(package.package)."))
            } else {
                byName[package.package] = package
            }
        }

        let selected = Array(byName.values)
        let providedBy = Dictionary(grouping: selected.flatMap { package in
            package.provides.map { ($0, package) }
        }, by: { $0.0 }).mapValues { $0.map(\.1) }

        var dependencies: [String: Set<String>] = [:]
        for package in selected {
            for clause in package.preDepends + package.depends {
                let candidates = clause.alternatives.compactMap { alternative -> DebPackageMetadata? in
                    if let direct = byName[alternative.package] {
                        return (alternative.constraint.map { $0.accepts(direct.version) } ?? true) ? direct : nil
                    }
                    return providedBy[alternative.package]?.first(where: {
                        alternative.constraint == nil
                    })
                }
                if let match = candidates.first {
                    if match.package != package.package {
                        dependencies[package.package, default: []].insert(match.package)
                    }
                } else {
                    let names = clause.alternatives.map(\.package).joined(separator: " | ")
                    let id = "missing:\(package.package):\(names)"
                    findings.append(Finding(
                        id: id, kind: .missingDependency,
                        message: "\(package.package) requires \(names), but no compatible selected package provides it."))
                }
            }
            for clause in package.conflicts {
                for alternative in clause.alternatives {
                    if let other = byName[alternative.package],
                        alternative.constraint.map({ $0.accepts(other.version) }) ?? true
                    {
                        findings.append(Finding(
                            id: "conflict:\(package.package):\(other.package)",
                            kind: .conflict,
                            message: "\(package.package) conflicts with selected package \(other.package)."))
                    }
                }
            }
        }

        var visiting = Set<String>()
        var visited = Set<String>()
        var order: [String] = []
        var cycleNodes = Set<String>()
        func visit(_ name: String, stack: [String]) {
            if visited.contains(name) { return }
            if visiting.contains(name) {
                cycleNodes.formUnion(stack.drop(while: { $0 != name }))
                cycleNodes.insert(name)
                return
            }
            visiting.insert(name)
            for dependency in (dependencies[name] ?? []).sorted() {
                visit(dependency, stack: stack + [name])
            }
            visiting.remove(name)
            visited.insert(name)
            order.append(name)
        }
        for name in byName.keys.sorted() { visit(name, stack: []) }
        if !cycleNodes.isEmpty {
            let names = cycleNodes.sorted()
            findings.append(Finding(
                id: "cycle:" + names.joined(separator: ","),
                kind: .dependencyCycle,
                message: "Selected tweak packages contain a dependency cycle: \(names.joined(separator: ", "))."))
        }
        return Result(
            installationOrder: order,
            findings: findings.sorted { $0.id < $1.id })
    }
}

/// Debian's version ordering (epoch, upstream version, Debian revision).
/// This implements the ordering rules needed to evaluate package constraints.
public enum DebianVersion {
    public static func compare(_ lhs: String, _ rhs: String) -> Int {
        let left = split(lhs)
        let right = split(rhs)
        if left.epoch != right.epoch { return left.epoch < right.epoch ? -1 : 1 }
        let upstream = comparePart(left.upstream, right.upstream)
        return upstream == 0 ? comparePart(left.revision, right.revision) : upstream
    }

    private static func split(_ value: String) -> (epoch: UInt64, upstream: String, revision: String) {
        var rest = value
        var epoch: UInt64 = 0
        if let colon = rest.firstIndex(of: ":"),
            let parsed = UInt64(rest[..<colon])
        {
            epoch = parsed
            rest = String(rest[rest.index(after: colon)...])
        }
        if let dash = rest.lastIndex(of: "-") {
            return (epoch, String(rest[..<dash]), String(rest[rest.index(after: dash)...]))
        }
        return (epoch, rest, "0")
    }

    private static func order(_ byte: UInt8?) -> Int {
        guard let byte else { return 0 }
        if byte == 126 { return -1 }
        if (65...90).contains(byte) || (97...122).contains(byte) { return Int(byte) }
        return Int(byte) + 256
    }

    private static func comparePart(_ lhs: String, _ rhs: String) -> Int {
        let a = Array(lhs.utf8)
        let b = Array(rhs.utf8)
        var i = 0
        var j = 0
        while i < a.count || j < b.count {
            while (i < a.count && !(48...57).contains(a[i]))
                || (j < b.count && !(48...57).contains(b[j]))
            {
                let x = i < a.count && !(48...57).contains(a[i]) ? order(a[i]) : order(nil)
                let y = j < b.count && !(48...57).contains(b[j]) ? order(b[j]) : order(nil)
                if x != y { return x < y ? -1 : 1 }
                if i < a.count && !(48...57).contains(a[i]) { i += 1 }
                if j < b.count && !(48...57).contains(b[j]) { j += 1 }
            }
            while i < a.count && a[i] == 48 { i += 1 }
            while j < b.count && b[j] == 48 { j += 1 }
            let startI = i
            let startJ = j
            while i < a.count && (48...57).contains(a[i]) { i += 1 }
            while j < b.count && (48...57).contains(b[j]) { j += 1 }
            let lenA = i - startI
            let lenB = j - startJ
            if lenA != lenB { return lenA < lenB ? -1 : 1 }
            if lenA > 0 {
                for offset in 0..<lenA where a[startI + offset] != b[startJ + offset] {
                    return a[startI + offset] < b[startJ + offset] ? -1 : 1
                }
            }
        }
        return 0
    }
}
