// Copyright (c) KagiStore. All rights reserved.

import Foundation

/// Produces RFC 4918 `207 Multi-Status` responses for a directory or file.
public enum WebDAVResponseBuilder {
    public enum ResponseError: Error, Equatable {
        case invalidPath
        case missingResource
    }

    public static func propfindXML(
        rootDirectory: URL,
        relativePath: String,
        depth: Int = 1,
        fileManager: FileManager = .default
    ) throws -> String {
        guard depth == 0 || depth == 1 else { throw ResponseError.invalidPath }
        let root = rootDirectory.standardizedFileURL.resolvingSymlinksInPath()
        let requestedURL = try resolve(relativePath: relativePath, inside: root)
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: requestedURL.path, isDirectory: &isDirectory) else {
            throw ResponseError.missingResource
        }

        var resources: [URL] = [requestedURL]
        if isDirectory.boolValue, depth == 1 {
            let children = try fileManager.contentsOfDirectory(
                at: requestedURL,
                includingPropertiesForKeys: [
                    .isSymbolicLinkKey,
                    .isDirectoryKey,
                    .fileSizeKey,
                    .contentModificationDateKey
                ],
                options: [.skipsHiddenFiles]
            )
            for child in children.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                let values = try child.resourceValues(forKeys: [.isSymbolicLinkKey])
                guard values.isSymbolicLink != true else { continue }
                resources.append(child)
            }
        }

        _ = try normalizedRelativePath(relativePath)
        let responses = try resources.map { resource in
            try responseElement(for: resource, root: root)
        }.joined()
        return "<?xml version=\"1.0\" encoding=\"utf-8\"?>\n"
            + "<d:multistatus xmlns:d=\"DAV:\">\(responses)</d:multistatus>"
    }

    private static func responseElement(for url: URL, root: URL) throws -> String {
        let resolvedURL = url.standardizedFileURL.resolvingSymlinksInPath()
        guard resolvedURL.path == root.path || resolvedURL.path.hasPrefix(root.path + "/") else {
            throw ResponseError.invalidPath
        }
        let values = try resolvedURL.resourceValues(forKeys: [
            .isDirectoryKey,
            .fileSizeKey,
            .contentModificationDateKey
        ])
        let isDirectory = values.isDirectory == true
        let relative: String
        if resolvedURL.path == root.path {
            relative = ""
        } else if resolvedURL.path.hasPrefix(root.path + "/") {
            relative = String(resolvedURL.path.dropFirst(root.path.count + 1))
        } else {
            throw ResponseError.invalidPath
        }
        let name = relative.split(separator: "/").last.map(String.init) ?? ""
        let encodedPath = relative
            .split(separator: "/")
            .map { encodePathComponent(String($0)) }
            .joined(separator: "/")
        let href = "/" + (encodedPath.isEmpty ? "" : "\(encodedPath)\(isDirectory ? "/" : "")")
        let modified = values.contentModificationDate.map { httpDate($0) } ?? ""
        let length = isDirectory ? "" : "<d:getcontentlength>\(values.fileSize ?? 0)</d:getcontentlength>"
        let resourceType = isDirectory ? "<d:collection/>" : ""
        let contentType = isDirectory ? "httpd/unix-directory" : "application/octet-stream"
        let displayName = xmlEscape(name.isEmpty ? "/" : name)
        // Assembled from one fragment per DAV property so the XML stays readable and each
        // line stays inside the project's width limit.
        let properties = [
            "<d:displayname>\(displayName)</d:displayname>",
            "<d:resourcetype>\(resourceType)</d:resourcetype>",
            "<d:getcontenttype>\(contentType)</d:getcontenttype>",
            length,
            "<d:getlastmodified>\(modified)</d:getlastmodified>"
        ].joined()
        return "<d:response><d:href>\(xmlEscape(href))</d:href>"
            + "<d:propstat><d:prop>\(properties)</d:prop>"
            + "<d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response>"
    }

    private static func resolve(relativePath: String, inside root: URL) throws -> URL {
        let normalized = try normalizedRelativePath(relativePath)
        let components = normalized.split(separator: "/").map(String.init)
        let result = components.reduce(root) { directory, component in
            directory.appendingPathComponent(component, isDirectory: false)
        }.standardizedFileURL.resolvingSymlinksInPath()
        guard result.path == root.path || result.path.hasPrefix(root.path + "/") else {
            throw ResponseError.invalidPath
        }
        return result
    }

    private static func encodePathComponent(_ component: String) -> String {
        var allowedCharacters = CharacterSet.urlPathAllowed
        allowedCharacters.remove(charactersIn: "/?#%")
        return component.addingPercentEncoding(withAllowedCharacters: allowedCharacters) ?? component
    }

    private static func normalizedRelativePath(_ path: String) throws -> String {
        guard !path.contains("\\"), !path.contains("\0") else { throw ResponseError.invalidPath }
        let decoded = path.removingPercentEncoding ?? path
        guard !decoded.contains("\\"), !decoded.contains("\0") else { throw ResponseError.invalidPath }
        let parts = decoded.split(separator: "/", omittingEmptySubsequences: true)
        guard !parts.contains(where: { $0 == "." || $0 == ".." }) else { throw ResponseError.invalidPath }
        return parts.map(String.init).joined(separator: "/")
    }

    private static func xmlEscape(_ value: String) -> String {
        value
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }

    private static func httpDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        return formatter.string(from: date)
    }
}
