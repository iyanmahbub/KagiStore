// Copyright (c) KagiStore. All rights reserved.

import Foundation

/// Follow-up steps the user chose for imported and signed apps.
///
/// Every rule is off by default because each one either deletes files or contacts Apple on the
/// user's behalf.
public struct SigningAutomationRules: Equatable, Sendable {
    /// `UserDefaults` keys shared by the Settings toggles and the code that runs the rules.
    public enum Key {
        public static let autoSign = "signingRules.autoSign"
        public static let installAfterSigning = "signingRules.installAfterSigning"
        public static let deleteAfterSigning = "signingRules.deleteAfterSigning"
        public static let deleteAfterInstalling = "signingRules.deleteAfterInstalling"
    }

    /// Signs every newly imported app with the preferred certificate or Apple ID.
    public var autoSign: Bool
    /// Installs the signed app on this device as soon as signing finishes.
    public var installAfterSigning: Bool
    /// Removes the unsigned source archive once the signed copy is saved.
    public var deleteAfterSigning: Bool
    /// Removes the signed archive once the app is installed.
    public var deleteAfterInstalling: Bool

    public init(
        autoSign: Bool = false,
        installAfterSigning: Bool = false,
        deleteAfterSigning: Bool = false,
        deleteAfterInstalling: Bool = false
    ) {
        self.autoSign = autoSign
        self.installAfterSigning = installAfterSigning
        self.deleteAfterSigning = deleteAfterSigning
        self.deleteAfterInstalling = deleteAfterInstalling
    }

    public init(defaults: UserDefaults) {
        self.init(
            autoSign: defaults.bool(forKey: Key.autoSign),
            installAfterSigning: defaults.bool(forKey: Key.installAfterSigning),
            deleteAfterSigning: defaults.bool(forKey: Key.deleteAfterSigning),
            deleteAfterInstalling: defaults.bool(forKey: Key.deleteAfterInstalling)
        )
    }

    public static func stored(in defaults: UserDefaults = .standard) -> SigningAutomationRules {
        SigningAutomationRules(defaults: defaults)
    }

    /// Both deletion rules together leave no local archive to renew the app from.
    public var removesEveryArchive: Bool {
        deleteAfterSigning && deleteAfterInstalling
    }
}

/// Moments in an app's life at which the rules are evaluated.
public enum SigningAutomationStage: Equatable, Sendable {
    /// An archive was just added to the Library.
    case imported
    /// A signed archive was saved.
    case signed
    /// The signed archive reached the device.
    case installed
}

/// What the caller knows about the app and the device when a stage is reached.
public struct SigningAutomationContext: Equatable, Sendable {
    public var hasSigningIdentity: Bool
    public var isEncrypted: Bool

    public init(hasSigningIdentity: Bool = false, isEncrypted: Bool = false) {
        self.hasSigningIdentity = hasSigningIdentity
        self.isEncrypted = isEncrypted
    }
}

public enum SigningAutomationAction: Equatable, Sendable {
    case sign
    case install
    case deleteSourceArchive
    case deleteSignedArchive
}

/// Turns the chosen rules into an ordered list of actions for one stage.
public enum SigningAutomationPlanner {
    public static func actions(
        after stage: SigningAutomationStage,
        rules: SigningAutomationRules,
        context: SigningAutomationContext = SigningAutomationContext()
    ) -> [SigningAutomationAction] {
        switch stage {
        case .imported:
            // FairPlay-encrypted archives cannot be re-signed, so the rule skips them instead of failing.
            return rules.autoSign && context.hasSigningIdentity && !context.isEncrypted ? [.sign] : []
        case .signed:
            // The install reads the signed archive and the source deletion does not, so install goes first.
            var plan: [SigningAutomationAction] = []
            if rules.installAfterSigning { plan.append(.install) }
            if rules.deleteAfterSigning { plan.append(.deleteSourceArchive) }
            return plan
        case .installed:
            return rules.deleteAfterInstalling ? [.deleteSignedArchive] : []
        }
    }
}

/// Decides which files a cleanup rule may touch.
public enum ArchiveCleanupPolicy {
    /// Keeps only files that live strictly inside one of the app-owned directories.
    ///
    /// Comparison is by resolved path component, so `/Library/ImportedIPAs-old` is not inside
    /// `/Library/ImportedIPAs`, `..` segments are collapsed, and a symbolic link that points
    /// outside an owned directory is rejected. A rule can therefore never delete a file the user
    /// picked from Files.
    public static func removable(_ candidates: [URL], within ownedDirectories: [URL]) -> [URL] {
        let roots = ownedDirectories.map(resolvedComponents)
        return candidates.filter { candidate in
            let components = resolvedComponents(candidate)
            return roots.contains { root in
                !root.isEmpty && components.count > root.count && Array(components.prefix(root.count)) == root
            }
        }
    }

    private static func resolvedComponents(_ url: URL) -> [String] {
        url.standardizedFileURL.resolvingSymlinksInPath().pathComponents
    }
}
