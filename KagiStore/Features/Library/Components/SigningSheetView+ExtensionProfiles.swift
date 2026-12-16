// Copyright (c) KagiStore. All rights reserved.

import SwiftUI

extension SigningSheetView {
    @ViewBuilder
    var extensionProfilesSection: some View {
        ExtensionProfilesSigningSection(
            identifiers: embeddedExtensionIdentifiers,
            candidates: method == .certificate ? extensionProfileCandidates : [],
            isLoading: isLoadingExtensionIdentifiers,
            loadError: extensionProfileLoadError,
            allowsProfileAssignment: method == .certificate,
            selectedProfileIDs: $selectedExtensionProfileIDs,
            strippedExtensionIdentifiers: $strippedExtensionIdentifiers,
            removeUncoveredExtensions: $removeUncoveredExtensions
        )
    }

}
