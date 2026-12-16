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
        let storeDirectory = container.jitScriptStoreDirectory
        let bundleIdentifiers = Set(apps.map(\.bundleIdentifier))
        let scanTask = Task.detached(priority: .utility) {
            guard let store = try? JITScriptStore(directory: storeDirectory) else { return Set<String>() }
            var matches = Set<String>()
            for bundleIdentifier in bundleIdentifiers {
                do {
                    guard !Task.isCancelled,
                          let script = try await store.assignedScript(for: bundleIdentifier),
                          URL(fileURLWithPath: script.record.fileName).pathExtension.lowercased() == "js" else {
                        continue
                    }
                    matches.insert(bundleIdentifier)
                } catch {
                    continue
                }
            }
            return matches
        }
        let assigned = await withTaskCancellationHandler {
            await scanTask.value
        } onCancel: {
            scanTask.cancel()
        }
        guard !Task.isCancelled else { return }
        assignedJITBundleIdentifiers = assigned
    }
}
