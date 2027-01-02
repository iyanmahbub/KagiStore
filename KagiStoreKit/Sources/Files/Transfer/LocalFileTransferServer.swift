//
//  LocalFileTransferServer.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// The routing and authorisation rules of the local file-transfer server.
///
/// The server exists so a Mac can drag an `.ipa` onto a phone without a cable:
/// a plain HTTP `PUT`/`POST` for the upload, and WebDAV verbs so the same URL
/// mounts in Finder. The rules that matter are not the socket — they are which
/// verbs are allowed, which paths are inside the workspace, and what the server
/// does with a request that has no valid credential. Those are pure decisions,
/// so they are decided here and tested, not discovered at runtime.
public struct LocalFileTransferServer: Sendable, Equatable {
    /// What a request may do.
    public enum Route: String, Sendable, Equatable, CaseIterable {
        /// `GET /` — the drop page.
        case dropPage
        /// `POST /upload` — a browser form upload.
        case upload
        /// `PUT /<path>` — a WebDAV/Finder upload.
        case davPut
        /// `GET /<path>` — a WebDAV/Finder download.
        case davGet
        /// `DELETE /<path>` — remove an uploaded file.
        case davDelete
        /// `PROPFIND /<path>` — Finder's directory listing.
        case davPropfind
        /// `MKCOL /<path>` — Finder's folder creation.
        case davMkcol
        /// `OPTIONS` — Finder's capability probe.
        case davOptions

        public var verb: String {
            switch self {
            case .dropPage, .davGet: return "GET"
            case .upload: return "POST"
            case .davPut: return "PUT"
            case .davDelete: return "DELETE"
            case .davPropfind: return "PROPFIND"
            case .davMkcol: return "MKCOL"
            case .davOptions: return "OPTIONS"
            }
        }

        public var isWebDAV: Bool {
            switch self {
            case .davPut, .davGet, .davDelete, .davPropfind, .davMkcol, .davOptions: return true
            case .dropPage, .upload: return false
            }
        }
    }

    /// How a request proves it may write.
    ///
    /// The password itself is never stored here: a digest of it is, and the
    /// comparison is constant-time over that digest, so an observer of the
    /// settings screen learns nothing and a timing probe learns nothing either.
    public enum Authorization: Sendable, Equatable {
        /// No credential: only allowed on a loopback-only server the user started
        /// explicitly, and only for reading the drop page.
        case open
        /// HTTP Basic with the given user name and password digest.
        case basic(username: String, passwordDigest: String)
        /// A bearer token, compared by digest.
        case bearer(tokenDigest: String)

        /// Builds a Basic credential from a password the user typed.
        public static func basic(username: String, password: String) -> Authorization? {
            guard !username.isEmpty, !password.isEmpty else { return nil }
            return .basic(username: username, passwordDigest: digest(password))
        }

        public static func bearer(token: String) -> Authorization? {
            guard !token.isEmpty else { return nil }
            return .bearer(tokenDigest: digest(token))
        }

        static func digest(_ value: String) -> String {
            VerifiedArchiveHash.digest(of: Data(value.utf8))
        }

        public var requiresCredential: Bool {
            self != .open
        }
    }

    /// Why a request was not handled.
    /// Why a request was not handled. An `Error` because the router returns it
    /// through `Result<String, Refusal>` and callers may rethrow it.
    public enum Refusal: Error, LocalizedError, Sendable, Equatable {
        /// The request carried no credential and the server requires one.
        case unauthorized(realm: String)
        /// The credential was wrong.
        case forbidden
        /// The verb is not one this server answers.
        case methodNotAllowed(allowed: [String])
        /// The path escapes the shared directory.
        case pathOutsideWorkspace(String)
        /// The request is larger than the server accepts.
        case tooLarge(limit: Int)
        /// Everything else, with the status to answer.
        case rejected(status: Int, detail: String)

        public var statusCode: Int {
            switch self {
            case .unauthorized: return 401
            case .forbidden: return 403
            case .methodNotAllowed: return 405
            case .pathOutsideWorkspace: return 403
            case .tooLarge: return 413
            case .rejected(let status, _): return status
            }
        }

        public var errorDescription: String? { message }

        public var message: String {
            switch self {
            case .unauthorized(let realm):
                return "Sign in to the \(realm) server to upload."
            case .forbidden: return "That credential was not accepted."
            case .methodNotAllowed(let allowed):
                return "Allowed: \(allowed.joined(separator: ", "))."
            case .pathOutsideWorkspace(let path):
                return "\(path) is outside the shared folder."
            case .tooLarge(let limit): return "The upload exceeds \(limit) bytes."
            case .rejected(_, let detail): return detail
            }
        }
    }

    /// The outcome of routing one request.
    public enum Decision: Sendable, Equatable {
        case serve(Route, path: String)
        case refuse(Refusal)

        public var route: Route? {
            if case .serve(let route, _) = self { return route }
            return nil
        }
    }

    /// A request as the router sees it, with the credential already separated.
    public struct Request: Sendable, Equatable {
        public let method: String
        /// The path, percent-decoded, as the client wrote it.
        public let path: String
        /// `Basic <base64>` or `Bearer <token>`, when present.
        public let authorizationHeader: String?
        /// `Content-Length`, when the client supplied it.
        public let contentLength: Int?

        public init(
            method: String, path: String, authorizationHeader: String? = nil,
            contentLength: Int? = nil
        ) {
            self.method = method.uppercased()
            self.path = path
            self.authorizationHeader = authorizationHeader
            self.contentLength = contentLength
        }
    }

    /// The port the drop page is advertised on.
    public let port: UInt16
    /// The realm shown in the sign-in prompt.
    public let realm: String
    public let authorization: Authorization
    /// The most one upload may be.
    public let maximumUploadBytes: Int

    public init(
        port: UInt16 = 8_080, realm: String = "KagiStore",
        authorization: Authorization = .open, maximumUploadBytes: Int = 4 * 1_024 * 1_024 * 1_024
    ) {
        self.port = port
        self.realm = realm
        self.authorization = authorization
        self.maximumUploadBytes = max(1, maximumUploadBytes)
    }

    /// Routes one request, or says why it was refused.
    ///
    /// The order is deliberate: the path is normalised first (so `..` cannot be
    /// authorised into another directory), then the verb, then the credential,
    /// then the size. A request with a bad path is refused the same way whether
    /// or not it carried a credential — an unauthenticated client learns nothing
    /// about the filesystem it cannot reach.
    public func route(_ request: Request) -> Decision {
        let normalized: String
        switch Self.normalize(request.path) {
        case .success(let path):
            normalized = path
        case .failure(let refusal):
            return .refuse(refusal)
        }
        guard let route = Self.route(for: request.method, path: normalized) else {
            return .refuse(
                .methodNotAllowed(
                    allowed: Route.allCases.filter { candidate in
                        candidate == .davOptions || Self.route(for: candidate.verb, path: normalized) != nil
                    }.map(\.verb).sorted()))
        }
        if route != .dropPage {
            // The policy layer cannot prove that a socket is loopback-only.
            // Therefore an open policy is read-only: every file operation,
            // including GET, requires an explicit credential.
            guard authorization.requiresCredential else {
                return .refuse(.unauthorized(realm: realm))
            }
            guard let header = request.authorizationHeader else {
                return .refuse(.unauthorized(realm: realm))
            }
            guard matches(header) else { return .refuse(.forbidden) }
        }
        if route == .upload || route == .davPut {
            if let length = request.contentLength, length > maximumUploadBytes {
                return .refuse(.tooLarge(limit: maximumUploadBytes))
            }
        }
        return .serve(route, path: normalized)
    }

    /// `""` for the root, `/`-joined components otherwise; `..` and absolute
    /// paths are refused rather than resolved.
    public static func normalize(_ path: String) -> Result<String, Refusal> {
        let decoded = path.removingPercentEncoding ?? path
        guard !decoded.contains("\0") else {
            return .failure(.pathOutsideWorkspace(path))
        }
        var components: [String] = []
        for component in decoded.split(separator: "/", omittingEmptySubsequences: true) {
            let piece = String(component)
            if piece == "." { continue }
            if piece == ".." { return .failure(.pathOutsideWorkspace(path)) }
            if piece.contains("\\") { return .failure(.pathOutsideWorkspace(path)) }
            components.append(piece)
        }
        if components.count > 32 { return .failure(.tooLarge(limit: 32)) }
        return .success(components.joined(separator: "/"))
    }

    static func route(for method: String, path: String) -> Route? {
        switch method {
        case "OPTIONS": return .davOptions
        case "PROPFIND": return .davPropfind
        case "MKCOL": return .davMkcol
        case "DELETE": return .davDelete
        case "PUT": return .davPut
        case "POST": return path == "upload" ? .upload : nil
        case "GET":
            if path.isEmpty { return .dropPage }
            return .davGet
        default:
            return nil
        }
    }

    /// Constant-time comparison over the stored digest.
    func matches(_ header: String) -> Bool {
        let parts = header.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
        guard parts.count == 2 else { return false }
        let scheme = parts[0].lowercased()
        let value = String(parts[1])
        switch authorization {
        case .open:
            return true
        case .basic(let username, let passwordDigest):
            guard scheme == "basic",
                let decoded = Data(base64Encoded: value),
                let text = String(data: decoded, encoding: .utf8),
                let separator = text.firstIndex(of: ":")
            else { return false }
            let suppliedUser = String(text[text.startIndex..<separator])
            let suppliedPassword = String(text[text.index(after: separator)...])
            guard suppliedUser == username else { return false }
            return Self.constantTimeEquals(
                Authorization.digest(suppliedPassword), passwordDigest)
        case .bearer(let tokenDigest):
            guard scheme == "bearer" else { return false }
            return Self.constantTimeEquals(Authorization.digest(value), tokenDigest)
        }
    }

    static func constantTimeEquals(_ lhs: String, _ rhs: String) -> Bool {
        let left = Array(lhs.utf8)
        let right = Array(rhs.utf8)
        guard left.count == right.count else { return false }
        var difference: UInt8 = 0
        for index in 0..<left.count {
            difference |= left[index] ^ right[index]
        }
        return difference == 0
    }

    /// The header a `PROPFIND` answer carries, so Finder shows a WebDAV mount.
    public static let webDAVAllowHeader = "OPTIONS, GET, PUT, DELETE, PROPFIND, MKCOL"
}
