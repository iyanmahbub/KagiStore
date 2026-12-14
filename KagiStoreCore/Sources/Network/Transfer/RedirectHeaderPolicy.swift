// Copyright (c) KagiStore. All rights reserved.

import Foundation

/// Removes origin-bound credentials when a download follows a redirect to another host.
public enum RedirectHeaderPolicy {
    public static func applying(to newRequest: URLRequest, from previousURL: URL?) -> URLRequest {
        guard let previousHost = previousURL?.host?.lowercased(),
              let nextHost = newRequest.url?.host?.lowercased(),
              previousHost != nextHost else {
            return newRequest
        }
        var sanitized = newRequest
        for name in ["Referer", "Cookie", "Authorization"] {
            sanitized.setValue(nil, forHTTPHeaderField: name)
        }
        return sanitized
    }
}
