// Copyright (c) KagiStore. All rights reserved.

import Foundation

enum WebDAVPortal {
    static func render(files: [String]) -> String {
        let rows = files
            .filter { !$0.hasPrefix(".") }
            .map { fileName in
                let href = htmlEscape("/\(encodePathComponent(fileName))")
                return "<li><a href=\"\(href)\">\(htmlEscape(fileName))</a></li>"
            }
            .joined()
        return """
        <!doctype html><html lang="en"><head><meta charset="utf-8">
        <meta name="viewport" content="width=device-width,initial-scale=1"><title>KagiStore WebDAV</title>
        <style>
        body{font-family:-apple-system,BlinkMacSystemFont,sans-serif;max-width:720px;margin:48px auto;padding:0 20px}
        ul{padding-left:18px}li{padding:6px 0}</style></head>
        <body><h1>WebDAV Mount</h1>
        <p>Mount this server in Finder (Go &gt; Connect to Server) or the Files app to move IPA, DEB, dylib,
        P12, and mobileprovision files.</p>
        <ul>\(rows.isEmpty ? "<li>No files yet.</li>" : rows)</ul></body></html>
        """
    }

    private static func encodePathComponent(_ value: String) -> String {
        value.utf8.map { byte in
            switch byte {
            case 0x30...0x39, 0x41...0x5A, 0x61...0x7A, 0x2D, 0x2E, 0x5F, 0x7E:
                String(bytes: [byte], encoding: .utf8) ?? ""
            default:
                String(format: "%%%02X", Int(byte))
            }
        }.joined()
    }

    private static func htmlEscape(_ value: String) -> String {
        value
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }
}
