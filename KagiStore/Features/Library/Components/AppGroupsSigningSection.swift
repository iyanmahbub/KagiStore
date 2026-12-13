// Copyright (c) KagiStore. All rights reserved.

import Foundation
import Signing
import SwiftUI

/// Profile-scoped App Groups selector; typed values are accepted only when the profile authorizes them.
struct AppGroupsSigningSection: View {
    let authorizedPatterns: [String]
    @Binding var selectedGroups: Set<String>
    @State private var groupInput = ""
    @State private var validationMessage: String?

    private var visibleGroups: [String] {
        let authorized = authorizedPatterns.filter(MobileProvisionParser.isValidAppGroupIdentifier)
        let selected = selectedGroups.filter {
            MobileProvisionParser.isAppGroupIdentifierAuthorized($0, by: authorizedPatterns)
        }
        return Array(Set(authorized + selected)).sorted()
    }

    var body: some View {
        Section {
            if visibleGroups.isEmpty {
                Text("The selected profile does not authorize any App Groups.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(visibleGroups, id: \.self) { group in
                    Toggle(isOn: Binding(
                        get: { selectedGroups.contains(group) },
                        set: { enabled in
                            if enabled {
                                selectedGroups.insert(group)
                            } else {
                                selectedGroups.remove(group)
                            }
                            validationMessage = nil
                        }
                    )) {
                        Text(group)
                            .font(.caption.monospaced())
                    }
                }
            }

            HStack {
                TextField("Add authorized group.* identifier", text: $groupInput)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("Add", action: addGroup)
                    .disabled(groupInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            if let validationMessage {
                Text(validationMessage)
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
        } header: {
            Text("App Groups")
        } footer: {
            Text("Only group identifiers granted by the selected provisioning profile can be selected or added.")
        }
    }

    private func addGroup() {
        let identifier = groupInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard MobileProvisionParser.isValidAppGroupIdentifier(identifier) else {
            validationMessage = "Use a concrete group.* identifier without wildcards."
            return
        }
        guard MobileProvisionParser.isAppGroupIdentifierAuthorized(identifier, by: authorizedPatterns) else {
            validationMessage = "This App Group is not authorized by the selected profile."
            return
        }
        selectedGroups.insert(identifier)
        groupInput = ""
        validationMessage = nil
    }
}
