import CoreDomain
import CoreInfrastructure

/// Tweak capability boundary.
public enum TweakEngine {
    /// Service contract for this engine.
    public protocol Service: AppService {}
}
