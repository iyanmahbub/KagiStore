// Copyright (c) KagiStore. All rights reserved.

import Foundation
import Storage
import SwiftUI

struct DiagnosticLogView: View {
    @Binding var entries: [String]
    let logger: KagiLogger
    let dismiss: () -> Void

    var body: some View {
        NavigationStack {
            List {
                if entries.isEmpty {
                    ContentUnavailableView(
                        "No diagnostics",
                        systemImage: "text.alignleft",
                        description: Text("Lifecycle events will appear here without credentials or file paths.")
                    )
                } else {
                    ForEach(entries.indices, id: \.self) { index in
                        Text(entries[index])
                            .font(.system(.footnote, design: .monospaced))
                    }
                }
            }
            .navigationTitle("Diagnostic Log")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Done", action: dismiss)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Clear") {
                        Task {
                            await logger.clear()
                            entries = []
                        }
                    }
                    .disabled(entries.isEmpty)
                }
            }
        }
    }
}
