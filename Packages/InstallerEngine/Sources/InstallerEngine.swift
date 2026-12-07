import CoreDomain
import CoreInfrastructure

/// Installation capability boundary.
public enum InstallerEngine {
    /// Service contract for this engine.
    public protocol Service: AppService {}
}
