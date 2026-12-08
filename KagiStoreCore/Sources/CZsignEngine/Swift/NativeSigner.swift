// Copyright (c) KagiStore. All rights reserved.

import CZsignEngineNative

/// App-facing entry point for signing a staged application bundle.
public enum CZsignEngineSigner {
    // Keep the bridge aligned with Zsign's fixed native argument list.
    // swiftlint:disable:next function_parameter_count
    public static func sign(
        appPath: String,
        provisionPath: String,
        p12Path: String,
        p12Password: String,
        entitlementsPath: String,
        customIdentifier: String,
        customName: String,
        customVersion: String,
        adhoc: Bool,
        removeProvision: Bool
    ) -> Bool {
        zsign(
            appPath,
            provisionPath,
            p12Path,
            p12Password,
            entitlementsPath,
            customIdentifier,
            customName,
            customVersion,
            adhoc,
            removeProvision,
            nil
        ) == 0
    }
}
