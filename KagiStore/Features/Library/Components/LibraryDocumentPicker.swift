// Copyright (c) KagiStore. All rights reserved.

import UIKit
import UniformTypeIdentifiers

/// Presents the Library import picker from the active UIKit controller, independently of SwiftUI sheets.
@MainActor
final class LibraryDocumentPicker: NSObject, UIDocumentPickerDelegate {
    static let shared = LibraryDocumentPicker()

    private var completion: (@MainActor @Sendable ([URL]) -> Void)?
    private var onPresentationFailure: (@MainActor @Sendable () -> Void)?
    private var contentTypes: [UTType] = []
    private var allowsMultipleSelection = false
    private var isPresenting = false

    @discardableResult
    func present(
        contentTypes: [UTType],
        allowsMultipleSelection: Bool = false,
        completion: @escaping @MainActor @Sendable ([URL]) -> Void,
        onUnavailable: @escaping @MainActor @Sendable () -> Void
    ) -> Bool {
        guard !isPresenting else { return false }
        self.contentTypes = contentTypes
        self.allowsMultipleSelection = allowsMultipleSelection
        self.completion = completion
        onPresentationFailure = onUnavailable
        isPresenting = true
        Task { @MainActor [weak self] in
            await self?.presentWhenReady()
        }
        return true
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        finish(with: urls)
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        finish(with: [])
    }

    private func presentWhenReady() async {
        for _ in 0..<8 {
            guard isPresenting else { return }
            if let presenter = Self.topViewController() {
                let picker = UIDocumentPickerViewController(forOpeningContentTypes: contentTypes, asCopy: true)
                picker.allowsMultipleSelection = allowsMultipleSelection
                picker.shouldShowFileExtensions = true
                picker.delegate = self
                presenter.present(picker, animated: true)
                return
            }
            try? await Task.sleep(nanoseconds: 150_000_000)
        }
        let failure = onPresentationFailure
        clearPendingPresentation()
        failure?()
    }

    private func finish(with urls: [URL]) {
        let handler = completion
        clearPendingPresentation()
        handler?(urls)
    }

    private func clearPendingPresentation() {
        completion = nil
        onPresentationFailure = nil
        isPresenting = false
    }

    private static func topViewController() -> UIViewController? {
        let activeScenes = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .filter { $0.activationState == .foregroundActive }
        guard let root = activeScenes
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)?
            .rootViewController else {
            return nil
        }
        return topViewController(from: root)
    }

    private static func topViewController(from controller: UIViewController) -> UIViewController? {
        guard !controller.isBeingDismissed, !controller.isBeingPresented else { return nil }
        if let presented = controller.presentedViewController {
            guard !presented.isBeingDismissed,
                  !presented.isBeingPresented,
                  !(presented is UIDocumentPickerViewController) else { return nil }
            return topViewController(from: presented)
        }
        if let navigation = controller as? UINavigationController,
           let visible = navigation.visibleViewController {
            return topViewController(from: visible)
        }
        if let tab = controller as? UITabBarController,
           let selected = tab.selectedViewController {
            return topViewController(from: selected)
        }
        return controller
    }
}
