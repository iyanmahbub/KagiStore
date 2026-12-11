// Copyright (c) KagiStore. All rights reserved.

import Storage

public struct AppleIDAuthenticationProgressState {
    public enum Status: Equatable, Sendable {
        case pending
        case current
        case completed
        case failed
        case notRequired
    }

    public struct Event: Sendable {
        public let operation: String
        public let stage: String
        public let severity: DiagnosticSeverity

        public init(operation: String, stage: String, severity: DiagnosticSeverity) {
            self.operation = operation
            self.stage = stage
            self.severity = severity
        }
    }

    public static func status(for operation: String, events: [Event]) -> Status {
        let matching = events.filter { $0.operation == operation }
        guard let latest = matching.last else {
            if operation == "apple-id-two-factor",
               events.contains(where: { $0.operation == "xcode-token-exchange" }) {
                return .notRequired
            }
            return .pending
        }
        if latest.severity == .error || latest.stage.hasSuffix("failed") { return .failed }
        if ["completed", "verified", "created-or-reused"].contains(latest.stage) { return .completed }
        return .current
    }
}
