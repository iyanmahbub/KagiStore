import CoreDomain
import CoreInfrastructure

/// Signing capability boundary.
public enum SigningEngine {
    /// Service contract for this engine.
    public protocol Service: AppService {}
}
