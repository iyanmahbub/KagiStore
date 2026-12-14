// Copyright (c) KagiStore. All rights reserved.

import Foundation
import SwiftUI

/// Supported in-app locale preferences; system mode follows the device locale and direction.
enum SettingsLanguage: String, CaseIterable, Hashable, Identifiable, Sendable {
    case system
    case english
    case arabic
    case chineseSimplified
    case french
    case german
    case hindi
    case italian
    case japanese
    case korean
    case portuguese
    case russian
    case spanish
    case turkish

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: "System Default"
        case .english: "English"
        case .arabic: "العربية"
        case .chineseSimplified: "简体中文"
        case .french: "Français"
        case .german: "Deutsch"
        case .hindi: "हिन्दी"
        case .italian: "Italiano"
        case .japanese: "日本語"
        case .korean: "한국어"
        case .portuguese: "Português"
        case .russian: "Русский"
        case .spanish: "Español"
        case .turkish: "Türkçe"
        }
    }

    var localeIdentifier: String {
        switch self {
        case .system: Locale.current.identifier
        case .english: "en"
        case .arabic: "ar"
        case .chineseSimplified: "zh-Hans"
        case .french: "fr"
        case .german: "de"
        case .hindi: "hi"
        case .italian: "it"
        case .japanese: "ja"
        case .korean: "ko"
        case .portuguese: "pt"
        case .russian: "ru"
        case .spanish: "es"
        case .turkish: "tr"
        }
    }

    var layoutDirection: LayoutDirection {
        self == .arabic ? .rightToLeft : .leftToRight
    }
}
