// Copyright (c) KagiStore. All rights reserved.

import Foundation
import SwiftUI

extension CertificatesView {
    func consumeCertificateBundleImport() {
        guard let url = container.tabs.consumeCertificateBundleImport() else { return }
        incomingCertificateBundleURL = url
        startsWithZIPImport = true
        showingImportSheet = true
    }
}
