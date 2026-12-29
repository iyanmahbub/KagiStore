//
//  InstallTargetResolver.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import KagiStoreKit

/// The single place the stored installation identifier is read and written.
///
/// Older builds kept one device identifier in user defaults and every install
/// path read that key directly. It stays the compatibility value — but it is now
/// written from the selected pairing record, so a selection changes what an
/// install targets. Nothing here reads a pairing payload: the record stays in the
/// device-only Keychain.
enum InstallTargetStorage {
    /// The key older builds wrote, still read by every install path.
    static let legacyDeviceUDIDKey = "deviceUDID"

    /// The identifier currently recorded for installation.
    ///
    /// A malformed value is treated as absent rather than passed into a request.
    static func storedDeviceUDID(defaults: UserDefaults = .standard) -> String? {
        DeviceIdentifierPolicy.normalized(defaults.string(forKey: legacyDeviceUDIDKey))
    }

    /// Records the preferred device's identifier after its selection persisted.
    ///
    /// With no record the stored value is left untouched, which is what keeps a
    /// device that predates pairing records installable without pairing again.
    static func applyPreferredDevice(
        _ record: PairingRecord?, defaults: UserDefaults = .standard
    ) {
        guard let udid = record?.deviceUDID, DeviceIdentifierPolicy.isValidUDID(udid) else {
            return
        }
        guard storedDeviceUDID(defaults: defaults) != udid else { return }
        defaults.set(udid, forKey: legacyDeviceUDIDKey)
        StoreLog.shared.info("installation", "Installation target follows the selected device.")
    }
}

/// Bridges the device selection the user made — pairing records, or the legacy
/// identifier an older build stored — to the installation request that runs.
///
/// The kit selector decides what is available; this type supplies the app's
/// facts. Both a selected pairing record and the legacy identifier are offered,
/// and only the former can authorize a device transport.
@MainActor
enum InstallTargetResolver {
    /// Capability and server facts for the current build.
    /// What a handoff route would do with `package`, asked of the kit's adapters.
    ///
    /// A route with no adapter in this build is refused rather than assumed available: the
    /// resolver never invents a delivery path.
    static func handoffVerdict(
        for package: InstallMethodPackage,
        facts: DeviceFacts,
        route: InstallationRouteID,
        methods: [any InstallMethodAdapter] = PackageHandoffAdapter.standard
    ) -> InstallMethodVerdict {
        guard let method = methods.first(where: { $0.route == route }) else {
            return .refused("This build has no adapter for \(route.rawValue).")
        }
        return method.assess(package, facts: facts)
    }

    static func facts(environment: AppEnvironment) -> InstallTargetSelector.Facts {
        InstallTargetSelector.Facts(
            tunnel: DeviceRuntimeCapabilities.current.directDeviceInstallAvailability(
                transportConfigured: false),
            localServerRunning: environment.installServer.isRunning)
    }

    /// The identifier stored by an older build, if it is still usable.
    static func legacyIdentifier(defaults: UserDefaults = .standard) -> String? {
        InstallTargetStorage.storedDeviceUDID(defaults: defaults)
    }

    /// The plan the installation UI shows and the pre-delivery check reuses.
    static func plan(environment: AppEnvironment) -> InstallTargetPlan {
        InstallTargetSelector.plan(
            devices: environment.pairingStore.records,
            selectedDeviceID: preferredDeviceID(environment: environment),
            legacyIdentifier: legacyIdentifier(),
            facts: facts(environment: environment))
    }

    /// The explicitly preferred device: the pairing store keeps the preferred
    /// record first, and the legacy identifier stands in only when no record
    /// exists for that device.
    static func preferredDeviceID(environment: AppEnvironment) -> String? {
        if let first = environment.pairingStore.records.first {
            return first.id
        }
        return legacyIdentifier().map { "identifier:\($0)" }
    }

    /// The UDID an installation request should carry.
    ///
    /// A pairing record wins over the legacy default because the user's selection
    /// is what the request must target; the legacy value remains the fallback so
    /// existing users keep installing without pairing again.
    static func deviceUDID(environment: AppEnvironment) -> String? {
        if let preferred = environment.pairingStore.records.first?.deviceUDID,
            DeviceIdentifierPolicy.isValidUDID(preferred)
        {
            return preferred
        }
        return legacyIdentifier()
    }

    /// Device-only variant for callers that run before or without an environment.
    static func deviceUDID(pairingRecords: [PairingRecord]) -> String? {
        if let preferred = pairingRecords.first?.deviceUDID,
            DeviceIdentifierPolicy.isValidUDID(preferred)
        {
            return preferred
        }
        return legacyIdentifier()
    }

    /// Identifier for synchronous view helpers, which cannot reach an
    /// environment; the selection keeps this value current.
    nonisolated static func storedDeviceUDID() -> String? {
        InstallTargetStorage.storedDeviceUDID()
    }

    /// Validates a channel immediately before delivery and returns the target the
    /// request must carry, or the reason it cannot start.
    static func validate(
        channel: InstallRequest.Channel,
        environment: AppEnvironment
    ) -> Result<InstallTarget, InstallTargetError> {
        let plan = plan(environment: environment)
        return InstallTargetSelector.validate(
            channel: channel,
            deviceID: preferredDeviceID(environment: environment),
            devices: plan.devices,
            facts: facts(environment: environment))
    }

    /// How the identifier an older build stored was carried forward.
    static func legacyMigrationOutcome(
        environment: AppEnvironment,
        defaults: UserDefaults = .standard
    ) -> LegacyDeviceIdentifierMigration.Outcome {
        LegacyDeviceIdentifierMigration.migrate(
            legacyIdentifier: legacyIdentifier(defaults: defaults),
            existing: plan(environment: environment).devices
        ).outcome
    }
}
