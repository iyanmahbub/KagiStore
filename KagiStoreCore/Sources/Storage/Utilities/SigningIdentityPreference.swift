// Copyright (c) KagiStore. All rights reserved.

import Foundation

/// Selects the previously used signing identity when it remains in the usable candidate set.
public enum SigningIdentityPreference {
    public static func preferred(
        previousIdentityID: UUID?,
        validCandidateIDs: [UUID]
    ) -> UUID? {
        if let previousIdentityID, validCandidateIDs.contains(previousIdentityID) {
            return previousIdentityID
        }
        return validCandidateIDs.first
    }
}
