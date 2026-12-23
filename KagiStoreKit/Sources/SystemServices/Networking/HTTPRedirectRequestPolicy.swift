//
//  HTTPRedirectRequestPolicy.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Applies a narrow policy to URLSession redirects without changing the
/// trust decision for the original, user-selected HTTPS or HTTP endpoint.
struct HTTPRedirectRequestPolicy: Sendable {
    let rejectPrivateNetworkDestinations: Bool

    init(rejectPrivateNetworkDestinations: Bool = false) {
        self.rejectPrivateNetworkDestinations = rejectPrivateNetworkDestinations
    }

    func redirectedRequest(_ proposed: URLRequest, from sourceURL: URL?) -> URLRequest? {
        guard let sourceURL,
            let destinationURL = proposed.url,
            let sourceOrigin = origin(of: sourceURL),
            let destinationOrigin = origin(of: destinationURL)
        else { return nil }
        if rejectPrivateNetworkDestinations,
            (try? SourceURLIdentity.normalizedURL(destinationURL, requireHTTPS: false)) == nil
        {
            return nil
        }

        // A redirect must remain HTTP(S), have a host, and contain no userinfo.
        // HTTPS sources may never be downgraded to plaintext.
        guard
            sourceURL.scheme?.lowercased() != "https"
                || destinationURL.scheme?.lowercased() == "https"
        else { return nil }

        var request = proposed
        if sourceOrigin.scheme != destinationOrigin.scheme
            || sourceOrigin.host != destinationOrigin.host
            || sourceOrigin.port != destinationOrigin.port
        {
            for header in ["Authorization", "Proxy-Authorization", "Cookie", "Referer"] {
                request.setValue(nil, forHTTPHeaderField: header)
            }
        }

        // Fragments are client-side state and must not follow a redirect.
        if var components = URLComponents(url: destinationURL, resolvingAgainstBaseURL: false),
            components.fragment != nil
        {
            components.fragment = nil
            request.url = components.url
        }
        return request
    }

    private func origin(of url: URL) -> (scheme: String, host: String, port: Int)? {
        guard let scheme = url.scheme?.lowercased(),
            scheme == "http" || scheme == "https",
            let host = url.host?.lowercased(), !host.isEmpty,
            url.user == nil, url.password == nil
        else { return nil }
        let defaultPort = scheme == "https" ? 443 : 80
        return (scheme, host, url.port ?? defaultPort)
    }
}

/// URLSession delegate that refuses HTTPS downgrades and strips credentials
/// when a redirect changes origin.
final class URLSessionRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let policy: HTTPRedirectRequestPolicy

    init(rejectPrivateNetworkDestinations: Bool = false) {
        policy = HTTPRedirectRequestPolicy(
            rejectPrivateNetworkDestinations: rejectPrivateNetworkDestinations)
        super.init()
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(policy.redirectedRequest(request, from: response.url ?? task.currentRequest?.url))
    }
}
