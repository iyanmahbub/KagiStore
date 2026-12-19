import Foundation

/// Decides which entitlements a signed binary ends up with.
///
/// The rule is conservative: a signed app may only carry entitlements its
/// provisioning profile grants, keyed to the exact bundle identifier being
/// signed. Requested extras are honored when the profile allows them and
/// dropped silently otherwise — a dropped capability degrades the app, while
/// a granted-but-uncovered entitlement fails the install outright.
public enum EntitlementsPolicy {
    public enum PolicyError: Error, Equatable {
        case profileDoesNotCover(bundleIdentifier: String, pattern: String)
        case profileExpired(Date)
        case missingTeamIdentifier
    }

    /// Builds the entitlements plist for one signed binary.
    ///
    /// - Parameters:
    ///   - profile: the provisioning profile the package is signed with.
    ///   - bundleIdentifier: the bundle identifier of the binary being
    ///     signed (the app's, or an extension's).
    ///   - requested: extra capabilities the user or the app asked for; each
    ///     is kept only when the profile also grants it.
    ///   - increaseMemoryLimit: adds the increased-memory-limit capability
    ///     when the profile carries it.
    public static func resolve(profile: ProvisioningProfile,
                               bundleIdentifier: String,
                               requested: [String: Any] = [:],
                               increaseMemoryLimit: Bool = false,
                               appGroups: Set<String>? = nil) throws -> [String: Any] {
        guard profile.isValid() else {
            throw PolicyError.profileExpired(profile.expirationDate)
        }
        guard profile.covers(bundleIdentifier: bundleIdentifier) else {
            throw PolicyError.profileDoesNotCover(
                bundleIdentifier: bundleIdentifier,
                pattern: profile.applicationIdentifier ?? "<missing>")
        }

        let granted = profile.entitlements
        guard let seed = profile.applicationSeed ?? granted["team-identifier"] as? String,
              !seed.isEmpty else {
            throw PolicyError.missingTeamIdentifier
        }

        var result: [String: Any] = [:]

        // Carry over every capability the profile grants, normalizing the
        // application identifier to the exact bundle being signed.
        for (key, value) in granted {
            if key == "application-identifier" || key == "com.apple.application-identifier" {
                result["application-identifier"] = "\(seed).\(bundleIdentifier)"
                continue
            }
            result[key] = value
        }

        // The team identifier must be present even when the profile omits it
        // from entitlements (older profiles only list it at the top level).
        if result["team-identifier"] == nil, let team = profile.teamIdentifiers.first {
            result["team-identifier"] = team
        }

        // Requested extras are intersected with the grant: asking for a
        // capability the profile does not carry must not fail the install.
        for (key, value) in requested where key != "application-identifier"
            && key != "com.apple.application-identifier" {
            if granted[key] != nil {
                result[key] = value
            }
        }

        if increaseMemoryLimit,
           granted["com.apple.developer.kernel.increased-memory-limit"] != nil {
            result["com.apple.developer.kernel.increased-memory-limit"] = true
        }

        // App-group selection narrows the profile's grant to the groups the
        // user picked; anything outside the grant is dropped like any other
        // ungranted capability.
        if let selection = appGroups,
           let grantedGroups = result["com.apple.security.application-groups"] as? [String] {
            let allowed = grantedGroups.filter { selection.contains($0) }
            if allowed.isEmpty {
                result.removeValue(forKey: "com.apple.security.application-groups")
            } else {
                result["com.apple.security.application-groups"] = allowed
            }
        }

        return result
    }

    /// Serializes resolved entitlements to the binary plist embedded in the
    /// signature.
    public static func encode(_ entitlements: [String: Any]) throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: entitlements,
                                           format: .binary, options: 0)
    }

    /// The keys a profile grants, for the certificates UI.
    public static func grantedKeys(of profile: ProvisioningProfile) -> [String] {
        profile.entitlements.keys.sorted()
    }
}
