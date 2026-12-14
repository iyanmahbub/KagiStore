// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import Signing
import Storage
import SwiftData
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Free Apple ID sign-in sheet with Anisette v3 server configuration and 2FA code prompt.
struct AppleIDSignInSheet: View {
    let container: AppContainer
    @Environment(\.dismiss) var dismiss
    @Environment(\.modelContext) var modelContext
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @Query(sort: \StoredAppleIDAccount.updatedAt, order: .reverse) var appleIDAccounts: [StoredAppleIDAccount]
    @AppStorage("deviceUDID") var deviceUDID = ""
    @AppStorage("anisetteServerMode") var anisetteServerMode = "default"
    @AppStorage("anisetteServerPresetIndex") var anisetteServerPresetIndex = 0
    @AppStorage("anisetteCustomServerURL") var customAnisetteServerURL = ""
    @AppStorage("developerDeviceName") var developerDeviceName = "iPhone"

    @AppStorage("appleIDRememberedEmail") var rememberedEmail = ""
    @State var email = ""
    @State var password = ""
    @State var showPassword = false
    @State var showUDIDDetails = false
    @State var rememberEmail = false
    @State var exportedP12Document: ExportedPKCS12Document?
    @State var signInStage = "Preparing secure sign-in…"
    @State var signInProgress = AppleIDSignInProgress()
    @AppStorage("appleIDAutomaticCertificateReplacement") var replaceExistingCertificateAutomatically = true
    @FocusState var focusedField: SignInField?

    enum SignInField: Hashable { case email, password }

    var isValidDeviceUDID: Bool {
        UDIDMatcher.isSupportedUDID(deviceUDID)
    }

    @State var anisetteURLString = ""
    @State var isSigningIn = false
    @State var needsUDIDEnrollment = false
    @State var deviceLookupUnavailable = false
    @State var isStartingUDIDEnrollment = false
    @State var enrollmentMessage: String?
    @State var exportedUDIDRootProfileURL: URL?
    @AppStorage("udidEnrollmentLocalRootTrusted") var udidEnrollmentLocalRootTrusted = false
    @State var udidEnrollmentServer: LocalUDIDProfileServer?
    @State var udidEnrollmentBackgroundTask: UDIDEnrollmentBackgroundTask?
    @State var isCheckingServer = false
    @State var showingAnisetteServerSheet = false
    @State var serverHealth: AnisetteServerHealth?
    @State var serverHealthError: String?
    @State var errorMessage: String?
    @State var cooldownUntil: Date?
    @State var awaiting2FA = false
    @State var twoFactorSentViaSMS = false
    @State var twoFactorCode = ""
    @State var twoFactorContinuation: CheckedContinuation<String?, Never>?
    @State var currentStep = 1
    @State var signedInTeamName: String?
    @State var signedInTeamIdentifier: String?
}
