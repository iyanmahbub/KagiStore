import Foundation

/// The engine a signing configuration asks for.
public enum EngineSelection: String, Codable, CaseIterable, Sendable {
    /// Resolve by capability compatibility, newest capable engine last.
    case automatic
    /// The original KagiStore pipeline.
    case core
    /// The staged resign flow with structural verification.
    case standard
    /// The deep-verification engine.
    case native

    public var displayName: String {
        switch self {
        case .automatic: return "Automatic"
        case .core: return "Core"
        case .standard: return "Standard"
        case .native: return "Native"
        }
    }

    /// Builds the concrete engine this selection names. `.automatic`
    /// resolves through `AutomaticSelection` instead.
    public func makeEngine() -> any SigningEngine {
        switch self {
        case .automatic:
            return CoreSigningEngine()
        case .core:
            return CoreSigningEngine()
        case .standard:
            return StandardSigningEngine()
        case .native:
            return NativeSigningEngine()
        }
    }
}
