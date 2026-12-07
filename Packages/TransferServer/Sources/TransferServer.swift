// Copyright (c) KagiStore. All rights reserved.

import CoreDomain
import CoreInfrastructure

/// Local transfer capability boundary.
public enum TransferServer {
    /// Service contract for this engine.
    public protocol Service: AppService {}
}
