// Copyright (c) KagiStore. All rights reserved.

import Foundation
import Storage

@MainActor
extension LibraryView {
    func refreshLiveContainerGuests() {
        guard let profiles = try? container.virtualContainerProfileStore.load() else {
            liveContainerGuests = []
            return
        }
        liveContainerGuests = profiles.flatMap { profile in
            container.makeAppContainerRuntime(for: profile).guests().map { guest in
                LibraryContainerGuest(profile: profile, guest: guest)
            }
        }
    }

    func refreshAssignedJITScripts() async {
        guard let store = try? container.makeJITScriptStore() else {
            assignedJITBundleIdentifiers = []
            return
        }
        var assigned = Set<String>()
        for bundleIdentifier in Set(apps.map(\.bundleIdentifier)) {
            do {
                guard let script = try await store.assignedScript(for: bundleIdentifier),
                      URL(fileURLWithPath: script.record.fileName).pathExtension.lowercased() == "js" else { continue }
                assigned.insert(bundleIdentifier)
            } catch {
                continue
            }
        }
        assignedJITBundleIdentifiers = assigned
    }
}
