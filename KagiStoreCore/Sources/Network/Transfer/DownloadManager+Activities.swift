// Copyright (c) KagiStore. All rights reserved.

#if os(iOS)
@preconcurrency import ActivityKit
#endif
import Foundation

extension DownloadManager {
    /// Applies the Settings opt-out and immediately ends existing download activities when disabled.
    public func setLiveActivitiesEnabled(_ enabled: Bool) {
        defaults.set(enabled, forKey: "liveActivitiesEnabled")
        #if os(iOS)
        guard !enabled else { return }
        let activities = Activity<DownloadActivityAttributes>.activities
        Task {
            for activity in activities {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
        }
        #endif
    }

    func updateActivity(for download: ManagedDownload, status: String, progress: Double) {
        #if os(iOS)
        let enabled = defaults.object(forKey: "liveActivitiesEnabled") as? Bool ?? true
        guard enabled, ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        let attributes = DownloadActivityAttributes(packageName: download.name, downloadID: download.id.uuidString)
        let state = DownloadActivityAttributes.ContentState(progress: progress, status: status)
        Task {
            let activity = Activity<DownloadActivityAttributes>.activities.first {
                $0.attributes.downloadID == download.id.uuidString
            }
            if let activity {
                await activity.update(ActivityContent(state: state, staleDate: nil))
            } else if status == "Downloading" {
                let content = ActivityContent(state: state, staleDate: nil)
                _ = try? Activity.request(attributes: attributes, content: content)
            }
        }
        #endif
    }

    func endActivity(_ id: UUID, after seconds: UInt64 = 0) {
        #if os(iOS)
        Task {
            if seconds > 0 { try? await Task.sleep(for: .seconds(Int64(seconds))) }
            let activities = Activity<DownloadActivityAttributes>.activities.filter {
                $0.attributes.downloadID == id.uuidString
            }
            for activity in activities {
                let dismissalDate = Date().addingTimeInterval(1)
                await activity.end(nil, dismissalPolicy: .after(dismissalDate))
            }
        }
        #endif
    }
}
