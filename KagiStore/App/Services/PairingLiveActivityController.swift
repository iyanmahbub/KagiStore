// Copyright (c) KagiStore. All rights reserved.

@preconcurrency import ActivityKit
import Foundation
import KagiStoreNetwork

/// Owns the short-lived verification Activity and never writes its code to app logs.
@MainActor
final class PairingLiveActivityController {
    static let shared = PairingLiveActivityController()

    private var activity: Activity<PairingVerificationActivityAttributes>?
    private var currentState: PairingActivityState?

    private init() {}

    func begin(code: String) async {
        guard ActivityAuthorizationInfo().areActivitiesEnabled,
              var state = try? PairingActivityState(verificationCode: code) else { return }
        await finish(status: .cancelled)
        try? state.transition(to: .verifying)
        currentState = state
        let attributes = PairingVerificationActivityAttributes()
        let contentState = PairingVerificationActivityAttributes.ContentState(
            verificationCode: state.verificationCode,
            status: .verifying
        )
        do {
            activity = try Activity.request(
                attributes: attributes,
                content: ActivityContent(state: contentState, staleDate: .now.addingTimeInterval(90)),
                pushType: nil
            )
        } catch {
            activity = nil
            currentState = nil
        }
    }

    func finish(status: PairingActivityStatus) async {
        guard let activity, var state = currentState,
              (try? state.transition(to: status)) != nil else { return }
        currentState = state
        let content = ActivityContent(
            state: PairingVerificationActivityAttributes.ContentState(
                verificationCode: state.verificationCode,
                status: state.status
            ),
            staleDate: .now
        )
        await activity.end(content, dismissalPolicy: .after(.now.addingTimeInterval(2)))
        self.activity = nil
        currentState = nil
    }
}
