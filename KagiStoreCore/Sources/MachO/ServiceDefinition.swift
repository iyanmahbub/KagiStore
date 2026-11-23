// Copyright (c) KagiStore. All rights reserved.

import KagiStoreDomain
import Storage

/// Tweak and IPA inspection capability boundary.
public enum MachOEngine {
    /// Service contract for this engine.
    public protocol Service: AppService {}
}
