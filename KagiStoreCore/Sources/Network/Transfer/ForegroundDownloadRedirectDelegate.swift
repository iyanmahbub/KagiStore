// Copyright (c) KagiStore. All rights reserved.

import Foundation

final class ForegroundDownloadRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    static let shared = ForegroundDownloadRedirectDelegate()

    nonisolated func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(RedirectHeaderPolicy.applying(to: request, from: response.url))
    }
}
