// Copyright (c) KagiStore. All rights reserved.

import KagiStoreDomain
import Storage

/// Signing capability boundary.
public enum SigningEngine {
    /// Service contract for this engine.
    public protocol Service: AppService {}
}
