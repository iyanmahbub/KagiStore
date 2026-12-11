// Copyright (c) KagiStore. All rights reserved.

import KagiStoreNetwork
import Storage
import UIKit
import UniformTypeIdentifiers

/// Share extension entry point: accepts repository JSON, `.ipa` files, and pairing records
/// and hands them to the host app through its URL scheme.
final class ShareViewController: UIViewController {
    private enum SharedPayload {
        case repository(URL)
        case ipa(URL)
        case certificate(URL)
        case provision(URL)
        case pairing(Data, suggestedName: String)
        case unsupported
    }

    private let statusLabel = UILabel()
    private let activity = UIActivityIndicatorView(style: .large)
    private var processed = false

    override func viewDidLoad() {
        super.viewDidLoad()
        configureUI()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !processed else { return }
        processed = true
        Task { await handleSharedItems() }
    }

    // MARK: - UI

    private func configureUI() {
        view.backgroundColor = .systemBackground

        statusLabel.text = "Preparing KagiStore…"
        statusLabel.font = .preferredFont(forTextStyle: .headline)
        statusLabel.textAlignment = .center
        statusLabel.numberOfLines = 0

        activity.startAnimating()

        let stack = UIStackView(arrangedSubviews: [activity, statusLabel])
        stack.axis = .vertical
        stack.spacing = 16
        stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -24)
        ])
    }

    private func setStatus(_ text: String, isError: Bool = false) {
        statusLabel.text = text
        statusLabel.textColor = isError ? .systemRed : .label
        if isError { activity.stopAnimating() }
    }

    // MARK: - Item handling

    // swiftlint:disable:next function_body_length
    private func handleSharedItems() async {
        guard let items = extensionContext?.inputItems as? [NSExtensionItem] else {
            finish(with: "Nothing to share.", isError: true)
            return
        }
        let attachments = items.flatMap { $0.attachments ?? [] }
        guard !attachments.isEmpty else {
            finish(with: "The share sheet did not include a file or link.", isError: true)
            return
        }

        do {
            let payload = try await firstSupportedPayload(in: attachments)
            switch payload {
            case .repository(let url):
                try openHostApp(with: "source", query: [URLQueryItem(name: "url", value: url.absoluteString)])
                finish(with: "Opening KagiStore to add the repository…")
            case .ipa(let ipaURL):
                let handoffURL: URL
                if ipaURL.isFileURL {
                    handoffURL = try copyIntoSharedContainer(ipaURL, preferredName: ipaURL.lastPathComponent)
                } else {
                    handoffURL = ipaURL
                }
                try openHostApp(with: "install", query: [URLQueryItem(name: "url", value: handoffURL.absoluteString)])
                finish(with: ipaURL.isFileURL
                    ? "Handing the shared IPA to KagiStore…"
                    : "Opening KagiStore to download the shared IPA…")
            case .certificate(let certificateURL):
                let handoffURL = certificateURL.isFileURL
                    ? try copyIntoSharedContainer(certificateURL, preferredName: certificateURL.lastPathComponent)
                    : certificateURL
                try openHostApp(
                    with: "certificate",
                    query: [URLQueryItem(name: "url", value: handoffURL.absoluteString)]
                )
                finish(with: "Handing the PKCS#12 certificate to KagiStore…")
            case .provision(let profileURL):
                let handoffURL = profileURL.isFileURL
                    ? try copyIntoSharedContainer(profileURL, preferredName: profileURL.lastPathComponent)
                    : profileURL
                try openHostApp(with: "provision", query: [URLQueryItem(name: "url", value: handoffURL.absoluteString)])
                finish(with: "Handing the provisioning profile to KagiStore…")
            case .pairing(let data, let suggestedName):
                let staged = try writeSharedData(data, preferredName: suggestedName)
                try openHostApp(with: "pairingfile", query: [URLQueryItem(name: "url", value: staged.absoluteString)])
                finish(with: "Handing the pairing record to KagiStore…")
            case .unsupported:
                finish(
                    with: "Share a repository link, an .ipa/.tipa, a .p12, a provisioning profile, or a pairing file.",
                    isError: true
                )
            }
        } catch {
            finish(with: error.localizedDescription, isError: true)
        }
    }

    private func firstSupportedPayload(in attachments: [NSItemProvider]) async throws -> SharedPayload {
        for provider in attachments {
            if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                if let url = try await loadURL(from: provider), let payload = classify(url) {
                    return payload
                }
            }
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                if let fileURL = try await loadFileURL(from: provider) {
                    if let payload = classify(fileURL) { return payload }
                    if fileURL.pathExtension.lowercased() == "plist"
                        || fileURL.pathExtension.lowercased() == "rppairing" {
                        let data = try BoundedFileReader.read(
                            from: fileURL,
                            maximumSize: Int64(PairingFileValidator.maximumFileSize)
                        )
                        return .pairing(data, suggestedName: fileURL.deletingPathExtension().lastPathComponent)
                    }
                }
            }
        }
        return .unsupported
    }

    // Classification deliberately handles URL schemes and the supported document extensions centrally.
    // swiftlint:disable:next cyclomatic_complexity
    private func classify(_ url: URL) -> SharedPayload? {
        let extensionName = url.pathExtension.lowercased()
        if url.isFileURL {
            switch extensionName {
            case "ipa", "tipa": return .ipa(url)
            case "p12", "pfx": return .certificate(url)
            case "mobileprovision", "provisionprofile": return .provision(url)
            default: return nil
            }
        }
        guard url.scheme?.lowercased() == "https" || url.scheme?.lowercased() == "http" else { return nil }
        switch extensionName {
        case "ipa", "tipa": return .ipa(url)
        case "p12", "pfx": return .certificate(url)
        case "mobileprovision", "provisionprofile": return .provision(url)
        case "json": return .repository(url)
        default:
            return url.host?.lowercased() == "github.com" ? .repository(url) : nil
        }
    }

    private func loadURL(from provider: NSItemProvider) async throws -> URL? {
        try await withCheckedThrowingContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.url.identifier) { item, error in
                if let error { return continuation.resume(throwing: error) }
                if let url = item as? URL { return continuation.resume(returning: url) }
                if let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) {
                    return continuation.resume(returning: url)
                }
                continuation.resume(returning: nil)
            }
        }
    }

    private func loadFileURL(from provider: NSItemProvider) async throws -> URL? {
        try await withCheckedThrowingContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier) { item, error in
                if let error { return continuation.resume(throwing: error) }
                if let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) {
                    return continuation.resume(returning: url)
                }
                if let url = item as? URL { return continuation.resume(returning: url) }
                continuation.resume(returning: nil)
            }
        }
    }

    // MARK: - Shared container

    private var sharedContainer: URL {
        let group = Bundle.main.object(forInfoDictionaryKey: "AppGroupIdentifier") as? String
            ?? "group.com.kagistore.app"
        return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)
            ?? FileManager.default.temporaryDirectory
    }

    /// Staged local file URLs are passed to the host app through a `file://` query value;
    /// remote IPA links stay HTTPS so the host can enqueue them as downloads.
    private func copyIntoSharedContainer(_ source: URL, preferredName: String) throws -> URL {
        let inbox = sharedContainer.appendingPathComponent("ShareInbox", isDirectory: true)
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        let safeName = URL(fileURLWithPath: preferredName).lastPathComponent
        let destination = inbox.appendingPathComponent("\(UUID().uuidString.prefix(8))-\(safeName)")
        let didAccess = source.startAccessingSecurityScopedResource()
        defer { if didAccess { source.stopAccessingSecurityScopedResource() } }
        if FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.removeItem(at: destination)
        }
        try FileManager.default.copyItem(at: source, to: destination)
        return destination
    }

    private func writeSharedData(_ data: Data, preferredName: String) throws -> URL {
        let inbox = sharedContainer.appendingPathComponent("ShareInbox", isDirectory: true)
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        let safeName = URL(fileURLWithPath: preferredName).lastPathComponent
        let destination = inbox.appendingPathComponent("\(UUID().uuidString.prefix(8))-\(safeName).rppairing")
        try data.write(to: destination, options: [.atomic, .completeFileProtection])
        return destination
    }

    // MARK: - Handoff

    /// Builds the host-app URL. Extension contexts cannot open URLs directly, so the
    /// responder chain is walked to `UIApplication`.
    private func openHostApp(with route: String, query: [URLQueryItem]) throws {
        var components = URLComponents()
        components.scheme = Bundle.main.object(forInfoDictionaryKey: "HostURLScheme") as? String ?? "kagistore"
        components.host = route
        components.queryItems = query
        guard let url = components.url else {
            throw NSError(
                domain: "KagiStoreShare",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Unable to build the KagiStore handoff URL."]
            )
        }
        var responder: UIResponder? = self
        while let current = responder {
            if let application = current as? UIApplication {
                application.open(url, options: [:], completionHandler: nil)
                return
            }
            responder = current.next
        }
        throw NSError(
            domain: "KagiStoreShare",
            code: 2,
            userInfo: [NSLocalizedDescriptionKey: "The KagiStore app is not reachable from this extension."]
        )
    }

    private func finish(with message: String, isError: Bool = false) {
        setStatus(message, isError: isError)
        guard !isError else { return }
        Task {
            try? await Task.sleep(for: .seconds(0.6))
            await MainActor.run { self.extensionContext?.completeRequest(returningItems: nil) }
        }
    }
}
