import UIKit
import UniformTypeIdentifiers
import KagiStoreKit

/// Receives shared files, links, and text, stages them for the host
/// app, and opens KagiStore with the matching deep link.
///
/// Payloads never leave the device: files are copied into the app group
/// inbox under a one-time ticket, and links travel in the URL itself.
final class ShareViewController: UIViewController {
    private var tickets: [String] = []
    private var link: URL?

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        Task { await collect() }
    }

    private func collect() async {
        guard let items = extensionContext?.inputItems as? [NSExtensionItem] else {
            finish()
            return
        }
        for item in items {
            for provider in item.attachments ?? [] {
                await consume(provider)
            }
        }
        finish()
    }

    private func consume(_ provider: NSItemProvider) async {
        // Web URLs and plain text can travel in the deep link directly.
        if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
            if let url = await loadURL(provider), isWebURL(url) {
                link = url
                return
            }
        }
        if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
            if let text = await loadText(provider),
               let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
               isWebURL(url) {
                link = url
                return
            }
        }
        // Everything else goes through the file inbox.
        if let file = await loadFile(provider) {
            let ticket = try? ShareStaging.stage(fileAt: file,
                                                 filename: file.lastPathComponent)
            if let ticket {
                tickets.append(ticket)
            }
        }
    }

    private func isWebURL(_ url: URL) -> Bool {
        let scheme = url.scheme?.lowercased()
        return scheme == "https" || scheme == "http"
    }

    private func loadURL(_ provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.url.identifier) { item, _ in
                continuation.resume(returning: item as? URL)
            }
        }
    }

    private func loadText(_ provider: NSItemProvider) async -> String? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.plainText.identifier) { item, _ in
                continuation.resume(returning: item as? String)
            }
        }
    }

    /// Copies a shared file into a temporary location the staging step
    /// can read after the provider's callback returns.
    private func loadFile(_ provider: NSItemProvider) async -> URL? {
        let candidates = provider.registeredTypeIdentifiers
        for type in candidates {
            if let url = await loadFileRepresentation(provider, type: type) {
                return url
            }
        }
        return nil
    }

    private func loadFileRepresentation(_ provider: NSItemProvider,
                                       type: String) async -> URL? {
        await withCheckedContinuation { continuation in
            provider.loadFileRepresentation(forTypeIdentifier: type) { url, _ in
                guard let url else {
                    continuation.resume(returning: nil)
                    return
                }
                // The callback's URL dies on return; copy it first.
                let staging = FileManager.default.temporaryDirectory
                    .appendingPathComponent("share-\(UUID().uuidString)-\(url.lastPathComponent)")
                do {
                    try FileManager.default.copyItem(at: url, to: staging)
                    continuation.resume(returning: staging)
                } catch {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    private func finish() {
        var components = URLComponents()
        components.scheme = "kagistore"
        components.host = "import"
        var query: [URLQueryItem] = []
        if !tickets.isEmpty {
            query.append(URLQueryItem(name: "tickets", value: tickets.joined(separator: ",")))
        }
        if let link {
            query.append(URLQueryItem(name: "link", value: link.absoluteString))
        }
        components.queryItems = query
        guard let target = components.url else {
            extensionContext?.completeRequest(returningItems: nil)
            return
        }
        extensionContext?.open(target) { _ in
            self.extensionContext?.completeRequest(returningItems: nil)
        }
    }
}
