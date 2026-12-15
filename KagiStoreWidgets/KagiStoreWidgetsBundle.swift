// Copyright (c) KagiStore. All rights reserved.

import SwiftUI
import WidgetKit

@main
struct KagiStoreWidgetsBundle: WidgetBundle {
    var body: some Widget {
        CertificateHealthWidget()
        DownloadLiveActivity()
        if #available(iOSApplicationExtension 17.0, *) {
            PairingVerificationLiveActivity()
        }
        if #available(iOSApplicationExtension 18.0, *) {
            KagiStoreSearchControl()
            KagiStoreImportIPAControl()
            KagiStoreDownloadCopiedLinkControl()
            KagiStoreSignLatestIPAControl()
            KagiStoreCertificateDaysControl()
        }
    }
}
