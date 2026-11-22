// Copyright (c) KagiStore. All rights reserved.

import Foundation
import OSLog

/// Shared logging facilities for KagiStore modules.
public enum KagiLogging {
    public static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "com.kagistore.app",
                                      category: "KagiStore")
}

/// Shared property-list serialization utilities.
public enum ArchiveUtilities {
    public static func propertyListData(from value: Any) throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: value, format: .binary, options: 0)
    }

    public static func propertyList(from data: Data) throws -> Any {
        try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
    }
}
