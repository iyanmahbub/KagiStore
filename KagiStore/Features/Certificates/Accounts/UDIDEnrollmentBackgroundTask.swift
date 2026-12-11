// Copyright (c) KagiStore. All rights reserved.

import Foundation
import UIKit

/// Stores a UIKit background-task token shared with its expiration callback.
final class UDIDEnrollmentBackgroundTask: @unchecked Sendable {
    private let lock = NSLock()
    private var identifier: UIBackgroundTaskIdentifier = .invalid

    func set(_ identifier: UIBackgroundTaskIdentifier) {
        lock.lock()
        defer { lock.unlock() }
        self.identifier = identifier
    }

    func take() -> UIBackgroundTaskIdentifier {
        lock.lock()
        defer { lock.unlock() }
        let current = identifier
        identifier = .invalid
        return current
    }
}

extension Notification.Name {
    static let udidEnrollmentCompleted = Notification.Name("KagiStoreUDIDEnrollmentCompleted")
}
