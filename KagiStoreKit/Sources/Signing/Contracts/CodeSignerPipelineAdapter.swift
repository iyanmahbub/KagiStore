//
//  CodeSignerPipelineAdapter.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Presents an existing signer as a pipeline the router can select and, when asked, fall
/// back from.
///
/// No signing logic lives here: the adapter reports the signer's own declared capabilities
/// and calls the signer's own `sign`. Its only decision is its position in the order —
/// Core first, then Standard, then Native — so a fallback chain is predictable rather than
/// whatever order an array happened to hold.
public struct CodeSignerPipelineAdapter: SigningPipelineAdapter {
    public let signer: any CodeSigner

    public init(signer: any CodeSigner) {
        self.signer = signer
    }

    public var backend: SigningPipelineIdentifier {
        switch signer.id {
        case .auto: .auto
        case .core: .core
        case .standard: .standard
        case .native: .native
        }
    }

    public var capabilities: SigningCapabilities { signer.capabilities }

    public var priority: Int {
        switch signer.id {
        case .auto: 4
        case .core: 3
        case .standard: 2
        case .native: 1
        }
    }

    public func sign(_ request: SigningRequest) async throws -> SigningResult {
        try await signer.sign(request)
    }
}

public extension CodeSignerPipelineAdapter {
    /// The router for a set of signers, ordered by the priority above rather than by the
    /// order they were registered.
    static func router(signers: [any CodeSigner]) -> SigningPipelineRouter {
        SigningPipelineRouter(adapters: signers.map(CodeSignerPipelineAdapter.init(signer:)))
    }
}
