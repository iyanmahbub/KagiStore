// Copyright (c) KagiStore. All rights reserved.

import SwiftUI
import WidgetKit

struct CertificateStatusWidget: Widget {
    let kind = "CertificateStatusWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: CertificateStatusProvider()) { _ in
            Text("Certificate Status")
                .containerBackground(.background, for: .widget)
        }
        .configurationDisplayName("Certificate Status")
        .description("Certificate status summary")
        .supportedFamilies([.systemSmall])
    }
}

private struct CertificateStatusProvider: TimelineProvider {
    func placeholder(in context: Context) -> CertificateStatusEntry {
        CertificateStatusEntry(date: .now)
    }

    func getSnapshot(in context: Context, completion: @escaping (CertificateStatusEntry) -> Void) {
        completion(CertificateStatusEntry(date: .now))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<CertificateStatusEntry>) -> Void) {
        completion(Timeline(entries: [CertificateStatusEntry(date: .now)], policy: .never))
    }
}

private struct CertificateStatusEntry: TimelineEntry {
    let date: Date
}
