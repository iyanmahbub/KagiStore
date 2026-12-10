// Copyright (c) KagiStore. All rights reserved.

import Foundation

/// Produces stable key/value changes between two reports.
public enum IPAStudioDiffer {
    public static func compare(_ before: IPAStudioReport, _ after: IPAStudioReport) -> IPAStudioDiffReport {
        var changes: [IPAStudioChange] = []
        appendDictionaryChanges(
            category: .infoPlist,
            before: before.infoPlistValues,
            after: after.infoPlistValues,
            into: &changes
        )
        appendDictionaryChanges(
            category: .entitlement,
            before: before.profileEntitlements,
            after: after.profileEntitlements,
            into: &changes
        )
        appendSetChanges(
            category: .linkedLibrary,
            before: Set(before.linkedLibraries),
            after: Set(after.linkedLibraries),
            into: &changes
        )
        appendSetChanges(
            category: .extensionBundle,
            before: Set(before.extensionBundleIdentifiers),
            after: Set(after.extensionBundleIdentifiers),
            into: &changes
        )
        if before.appIconData != after.appIconData {
            changes.append(IPAStudioChange(
                category: .appIcon,
                kind: changeKind(
                    oldValue: before.appIconData == nil ? nil : "image",
                    newValue: after.appIconData == nil ? nil : "image"
                ),
                key: "application-icon",
                oldValue: before.appIconPath,
                newValue: after.appIconPath
            ))
        }
        return IPAStudioDiffReport(
            changes: changes.sorted { lhs, rhs in
                if lhs.category.rawValue != rhs.category.rawValue {
                    return lhs.category.rawValue < rhs.category.rawValue
                }
                if lhs.key != rhs.key { return lhs.key < rhs.key }
                return lhs.kind.rawValue < rhs.kind.rawValue
            },
            archiveSizeDelta: sizeDelta(
                before: before.sizeBreakdown.ipaBytes,
                after: after.sizeBreakdown.ipaBytes
            )
        )
    }

    private static func appendDictionaryChanges(
        category: IPAStudioChange.Category,
        before: [String: String],
        after: [String: String],
        into changes: inout [IPAStudioChange]
    ) {
        for key in Set(before.keys).union(after.keys).sorted() {
            let oldValue = before[key]
            let newValue = after[key]
            guard oldValue != newValue else { continue }
            changes.append(IPAStudioChange(
                category: category,
                kind: changeKind(oldValue: oldValue, newValue: newValue),
                key: key,
                oldValue: oldValue,
                newValue: newValue
            ))
        }
    }

    private static func appendSetChanges(
        category: IPAStudioChange.Category,
        before: Set<String>,
        after: Set<String>,
        into changes: inout [IPAStudioChange]
    ) {
        for item in before.subtracting(after).sorted() {
            changes.append(IPAStudioChange(
                category: category,
                kind: .removed,
                key: item,
                oldValue: item,
                newValue: nil
            ))
        }
        for item in after.subtracting(before).sorted() {
            changes.append(IPAStudioChange(
                category: category,
                kind: .added,
                key: item,
                oldValue: nil,
                newValue: item
            ))
        }
    }

    private static func sizeDelta(before: Int64, after: Int64) -> Int64 {
        let (delta, overflow) = after.subtractingReportingOverflow(before)
        guard overflow else { return delta }
        return after >= 0 && before < 0 ? Int64.max : Int64.min
    }

    private static func changeKind(oldValue: String?, newValue: String?) -> IPAStudioChange.Kind {
        if oldValue == nil { return .added }
        if newValue == nil { return .removed }
        return .modified
    }
}
