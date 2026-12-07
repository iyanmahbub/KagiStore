// Copyright (c) KagiStore. All rights reserved.

import CoreDomain
import CoreInfrastructure

/// Installation capability boundary.
public enum InstallerEngine {
    /// Service contract for this engine.
    public protocol Service: AppService {}
}
