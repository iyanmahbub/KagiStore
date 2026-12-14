// Copyright (c) KagiStore. All rights reserved.

import Foundation

/// Shared Basic Authentication validation for the local transfer listeners.
enum TransferAuthentication {
    static func isAuthorized(_ request: HTTPRequestHead, credentials: TransferCredentials?) -> Bool {
        guard let credentials else { return true }
        guard let authorization = request.header("authorization") else { return false }
        let fields = authorization.split(separator: " ", maxSplits: 1)
        guard fields.count == 2,
              String(fields[0]).caseInsensitiveCompare("Basic") == .orderedSame,
              let decoded = Data(base64Encoded: String(fields[1])),
              let supplied = String(data: decoded, encoding: .utf8) else {
            return false
        }
        let expected = "\(credentials.username):\(credentials.password)"
        return ConstantTimeComparison.equal(Data(supplied.utf8), Data(expected.utf8))
    }
}
