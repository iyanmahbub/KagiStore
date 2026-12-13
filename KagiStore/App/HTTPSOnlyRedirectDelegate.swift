// Copyright (c) KagiStore. All rights reserved.

import Foundation

/// Prevents an HTTPS release download from following an insecure redirect.
final class HTTPSOnlyRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard request.url?.scheme?.lowercased() == "https", request.url?.host != nil else {
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }
}
