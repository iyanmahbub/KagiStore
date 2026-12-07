// Copyright (c) KagiStore. All rights reserved.

import CoreDomain
import CoreInfrastructure

/// Tweak capability boundary.
public enum TweakEngine {
    /// Service contract for this engine.
    public protocol Service: AppService {}
}
