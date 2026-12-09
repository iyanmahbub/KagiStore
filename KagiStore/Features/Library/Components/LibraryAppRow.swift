// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import KagiStoreMachO
import Signing
import Storage
import SwiftData
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct LibraryAppRow: View {
    let app: StoredLibraryApp
    let availableUpdateVersion: String?
    let certificateRevoked: Bool
    let onSignTap: () -> Void
    let onCloneTap: () -> Void
    let onFastRenewTap: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 12)
                .fill(LinearGradient(colors: [.blue.opacity(0.85), .indigo.opacity(0.85)],
                                                                                   startPoint: .topLeading,
                                                                                   endPoint: .bottomTrailing))
                .frame(width: 46, height: 46)
                .overlay {
                    Image(systemName: app.originKind == "signed" ? "checkmark.seal.fill" : "app.badge.fill")
                        .foregroundStyle(.white)
                }

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(app.name)
                        .font(.headline)
                        .lineLimit(1)
                    if let updateVer = availableUpdateVersion {
                        Text("Update \(updateVer)")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(.blue.opacity(0.15), in: Capsule())
                            .foregroundStyle(.blue)
                    }
                }

                Text("\(app.version) · \(app.bundleIdentifier)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                HStack(spacing: 6) {
                    Text(app.originKind.capitalized)
                        .font(.caption2.weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color.secondary.opacity(0.14), in: Capsule())

                    if let cloneSuffix = app.cloneSuffix {
                        Text("Clone · \(cloneSuffix)")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(.purple.opacity(0.14), in: Capsule())
                            .foregroundStyle(.purple)
                    }

                    if app.isFairPlayEncrypted {
                        Text("FairPlay Encrypted")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(.red.opacity(0.15), in: Capsule())
                            .foregroundStyle(.red)
                    }

                    if certificateRevoked {
                        Text("Revoked")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(.red.opacity(0.15), in: Capsule())
                            .foregroundStyle(.red)
                    }
                }
            }

            Spacer(minLength: 4)

            if let expirationDate = app.expirationDate {
                ExpiryStatusPill(expirationDate: expirationDate)
                    .fixedSize()
            }

            Button(app.originKind == "signed" ? "Re-Sign" : "Sign") {
                onSignTap()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Menu {
                Button("Create batch clones…", systemImage: "plus.square.on.square") {
                    onCloneTap()
                }
                .disabled(app.archiveURL == nil && app.originalArchiveURL == nil)
                if app.originKind == "signed" && app.signedViaAppleID {
                    Button("Renew profile on device", systemImage: "arrow.clockwise") {
                        onFastRenewTap()
                    }
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .accessibilityLabel("More app actions")
        }
        .padding(.vertical, 4)
    }
}
