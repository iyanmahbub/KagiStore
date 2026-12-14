// Copyright (c) KagiStore. All rights reserved.

import Foundation

extension StoredLibraryApp {
    /// Turns this unsigned entry into the signed app described by `signed`.
    ///
    /// The Delete After Signing rule removes the unsigned archive. Folding the signed result into
    /// the entry that referenced that archive leaves a single Library entry, and a screen that still
    /// shows this entry never loses its model while the rule runs.
    public func adoptSignedResult(of signed: StoredLibraryApp) {
        name = signed.name
        bundleIdentifier = signed.bundleIdentifier
        version = signed.version
        originKind = signed.originKind
        archiveURL = signed.archiveURL
        originalArchiveURL = nil
        archiveRelativePath = signed.archiveRelativePath
        originalArchiveRelativePath = nil
        minimumOSVersion = signed.minimumOSVersion ?? minimumOSVersion
        isFairPlayEncrypted = signed.isFairPlayEncrypted
        signedCertificateID = signed.signedCertificateID
        signingIdentityName = signed.signingIdentityName
        signedViaAppleID = signed.signedViaAppleID
        signedAt = signed.signedAt
        expirationDate = signed.expirationDate
        injectedTweakNames = signed.injectedTweakNames
        customEntitlementsXML = signed.customEntitlementsXML
        cloneSuffix = signed.cloneSuffix
    }
}
