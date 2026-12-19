import Foundation

/// Builds the manifest that hands a signed package to the system installer.
///
/// Over-the-air installation works through `itms-services`: a page (or the
/// app itself) opens a link carrying the URL of a small property list, and
/// the system downloads the package that manifest names. KagiStore builds
/// those manifests and the matching links; the manifest is served from the
/// website or from a local listener, never uploaded anywhere else.
public enum OTAManifest {
    public enum OTAError: Error, Equatable {
        case invalidBaseURL
    }

    /// A manifest ready to be serialized or served.
    public struct Manifest: Equatable, Sendable {
        public let bundleIdentifier: String
        public let title: String
        public let versionString: String
        /// Absolute URL of the signed package.
        public let packageURL: URL
        /// Optional SHA-256 of the package for display beside the prompt.
        public let packageChecksum: String?

        public init(bundleIdentifier: String, title: String, versionString: String,
                    packageURL: URL, packageChecksum: String? = nil) {
            self.bundleIdentifier = bundleIdentifier
            self.title = title
            self.versionString = versionString
            self.packageURL = packageURL
            self.packageChecksum = packageChecksum
        }

        /// The plist document the system installer reads.
        public func plist() -> Data {
            let document: [String: Any] = [
                "items": [
                    [
                        "assets": [
                            [
                                "kind": "software-package",
                                "url": packageURL.absoluteString,
                            ],
                        ],
                        "metadata": [
                            "bundle-identifier": bundleIdentifier,
                            "bundle-version": versionString,
                            "kind": "software",
                            "title": title,
                        ],
                    ],
                ],
            ]
            // The system accepts binary or XML; XML keeps the manifest
            // debuggable when it lands in server logs.
            return (try? PropertyListSerialization.data(fromPropertyList: document,
                                                       format: .xml,
                                                       options: 0)) ?? Data()
        }
    }

    /// Builds the manifest document.
    public static func make(bundleIdentifier: String, title: String,
                            versionString: String, packageURL: URL,
                            packageChecksum: String? = nil) -> Manifest {
        Manifest(bundleIdentifier: bundleIdentifier, title: title,
                 versionString: versionString, packageURL: packageURL,
                 packageChecksum: packageChecksum)
    }

    /// The `itms-services` link that triggers installation.
    ///
    /// - Parameters:
    ///   - manifestURL: where the manifest plist is reachable over HTTPS.
    public static func installLink(manifestURL: URL) throws -> URL {
        guard var components = URLComponents(url: manifestURL,
                                             resolvingAgainstBaseURL: false) else {
            throw OTAError.invalidBaseURL
        }
        components.scheme = "itms-services"
        components.host = nil
        components.path = ""
        components.queryItems = [
            URLQueryItem(name: "action", value: "download-manifest"),
            URLQueryItem(name: "url", value: manifestURL.absoluteString),
        ]
        guard let link = components.url else {
            throw OTAError.invalidBaseURL
        }
        return link
    }

    /// Convenience for serving manifests under a fixed site path:
    /// `<base>/manifests/<bundleIdentifier>.plist`.
    public static func manifestURL(base: URL, bundleIdentifier: String) -> URL {
        base.appendingPathComponent("manifests")
            .appendingPathComponent("\(bundleIdentifier).plist")
    }
}
