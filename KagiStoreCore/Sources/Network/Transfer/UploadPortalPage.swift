// Copyright (c) KagiStore. All rights reserved.

import Foundation

/// Browser upload page served by ``TransferHubServer``.
enum UploadPortalPage {
    private static let templateName = "UploadPortal"
    private static let acceptListToken = "{{ACCEPT_LIST}}"
    private static let supportedTypesToken = "{{SUPPORTED_TYPES}}"

    static func render(accept: [String]) -> String {
        guard let templateURL = Bundle.module.url(forResource: templateName, withExtension: "html"),
              let template = try? String(contentsOf: templateURL, encoding: .utf8) else {
            return "<!doctype html><html lang=\"en\"><body><p>Portal unavailable.</p></body></html>"
        }

        let acceptList = accept.map { "." + $0 }.joined(separator: ",")
        let supportedTypes = accept.map { $0.uppercased() }.joined(separator: ", ")
        return template
            .replacingOccurrences(of: acceptListToken, with: escapeHTML(acceptList))
            .replacingOccurrences(of: supportedTypesToken, with: escapeHTML(supportedTypes))
    }

    private static func escapeHTML(_ value: String) -> String {
        value
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }
}
