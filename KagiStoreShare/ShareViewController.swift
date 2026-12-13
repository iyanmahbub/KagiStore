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
        case archive(URL)
        case tweak(URL)
        case credential(URL, route: String)
        case pairing(Data, suggestedName: String)
        case unsupported

        var isUnsupported: Bool {
            if case .unsupported = self { return true }
            return false
        }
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
            let status = try handoff(payload)
            finish(with: status, isError: payload.isUnsupported)
        } catch {
            finish(with: error.localizedDescription, isError: true)
        }
    }

    private func handoff(_ payload: SharedPayload) throws -> String {
        switch payload {
        case .repository(let url):
            try openHostApp(with: "source", query: [URLQueryItem(name: "url", value: url.absoluteString)])
            return "Opening KagiStore to add the repository…"
        case .ipa(let source):
            let staged = source.isFileURL
                ? try copyIntoSharedContainer(source, preferredName: source.lastPathComponent)
                : source
            try openHostApp(with: "install", query: [URLQueryItem(name: "url", value: staged.absoluteString)])
            return source.isFileURL
                ? "Handing the shared IPA to KagiStore…"
                : "Opening KagiStore to download the shared IPA…"
        case .archive(let source):
            return try handoffFile(source, route: "archive", message: "Opening KagiStore to inspect the ZIP archive…")
        case .tweak(let source):
            return try handoffFile(source, route: "tweak", message: "Opening KagiStore to import the tweak…")
        case .credential(let source, let route):
            return try handoffFile(source, route: route, message: "Opening KagiStore to import the credential…")
        case .pairing(let data, let suggestedName):
            let staged = try writeSharedData(data, preferredName: suggestedName)
            try openHostApp(with: "pairingfile", query: [URLQueryItem(name: "url", value: staged.absoluteString)])
            return "Handing the pairing record to KagiStore…"
        case .unsupported:
            return "Share a repository link, an .ipa, or a pairing file."
        }
    }

    private func handoffFile(_ source: URL, route: String, message: String) throws -> String {
        let staged = source.isFileURL
            ? try copyIntoSharedContainer(source, preferredName: source.lastPathComponent)
            : source
        try openHostApp(with: route, query: [URLQueryItem(name: "url", value: staged.absoluteString)])
        return message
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
                    if ["plist", "rppairing", "mobiledevicepairing"].contains(fileURL.pathExtension.lowercased()) {
                        let maximumSize = Int64(PairingFileValidator.maximumFileSize)
                        let staged = try SecurityScopedFileCopier.copy(
                            from: fileURL,
                            to: sharedContainer.appendingPathComponent("ShareInbox", isDirectory: true),
                            maximumSize: maximumSize
                        )
                        defer { try? FileManager.default.removeItem(at: staged) }
                        let data = try BoundedFileReader.read(from: staged, maximumSize: maximumSize)
                        return .pairing(data, suggestedName: fileURL.deletingPathExtension().lastPathComponent)
                    }
                }
            }
        }
        return .unsupported
    }

    private func classify(_ url: URL) -> SharedPayload? {
        if url.isFileURL { return classifyLocalFile(url) }
        guard ["https", "http"].contains(url.scheme?.lowercased() ?? "") else { return nil }
        return classifyRemoteURL(url)
    }

    private func classifyLocalFile(_ url: URL) -> SharedPayload? {
        switch url.pathExtension.lowercased() {
        case "ipa", "tipa": .ipa(url)
        case "zip": .archive(url)
        case "deb", "dylib", "framework", "bundle", "appex": .tweak(url)
        case "p12", "pfx": .credential(url, route: "certificate")
        case "mobileprovision": .credential(url, route: "provision")
        default: nil
        }
    }

    private func classifyRemoteURL(_ url: URL) -> SharedPayload? {
        switch url.pathExtension.lowercased() {
        case "ipa", "tipa": .ipa(url)
        case "p12", "pfx": .credential(url, route: "certificate")
        case "mobileprovision": .credential(url, route: "provision")
        case "json": .repository(url)
        default: url.host?.lowercased() == "github.com" ? .repository(url) : nil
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
        guard let group = (Bundle.main.object(forInfoDictionaryKey: "AppGroupIdentifier") as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
              !group.isEmpty,
              !group.contains("$("),
              let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else {
            // Re-signers commonly remove App Group entitlements. Temporary storage keeps
            // the share extension usable without assuming the original team's container.
            return FileManager.default.temporaryDirectory
        }
        return container
    }

    /// Staged local file URLs are passed to the host app through a `file://` query value;
    /// remote IPA links stay HTTPS so the host can enqueue them as downloads.
    private func copyIntoSharedContainer(_ source: URL, preferredName: String) throws -> URL {
        let inbox = sharedContainer.appendingPathComponent("ShareInbox", isDirectory: true)
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        let safeName = URL(fileURLWithPath: preferredName).lastPathComponent
        return try SecurityScopedFileCopier.copy(
            from: source,
            to: inbox,
            preferredName: safeName,
            maximumSize: 8_589_934_592
        )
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
