//
//  EntitlementOverrides.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// An immutable, validated property-list snapshot for requested entitlements.
/// Serialization copies nested Foundation containers so requests can safely
/// cross actor boundaries without sharing mutable `[String: Any]` values.
public struct EntitlementOverrides: Sendable, Equatable {
    public enum ValidationError: Error, Equatable {
        case invalidPropertyList
        case malformedSnapshot
    }

    private enum Storage: Sendable, Equatable {
        case snapshot(Data)
        case invalid
    }

    private let storage: Storage

    public static let empty = EntitlementOverrides()

    /// Invalid property-list input is retained as an invalid state and rejected
    /// when a signing operation requests its dictionary representation.
    public init(_ values: [String: Any] = [:]) {
        guard PropertyListSerialization.propertyList(values, isValidFor: .binary) else {
            storage = .invalid
            return
        }
        do {
            storage = .snapshot(
                try PropertyListSerialization.data(
                    fromPropertyList: values,
                    format: .binary,
                    options: 0))
        } catch {
            storage = .invalid
        }
    }

    public func propertyListValues() throws -> [String: Any] {
        guard case .snapshot(let data) = storage else {
            throw ValidationError.invalidPropertyList
        }
        let value = try PropertyListSerialization.propertyList(
            from: data,
            options: [],
            format: nil)
        guard let values = value as? [String: Any] else {
            throw ValidationError.malformedSnapshot
        }
        return values
    }
}
