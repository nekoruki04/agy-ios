import Foundation
import SwiftUI

/// App language: follow the phone, or lock to English / Vietnamese.
/// Default is the system language; when the phone is set to Vietnamese, the UI is Vietnamese.
enum AppLanguage: String, CaseIterable, Identifiable {
    case system
    case english = "en"
    case vietnamese = "vi"

    var id: String { rawValue }

    var titleKey: String {
        switch self {
        case .system: "language.system"
        case .english: "language.english"
        case .vietnamese: "language.vietnamese"
        }
    }

    /// Locale used for native strings and for the dsh `__DSH_LOCALE__` bridge.
    var resolved: Locale {
        switch self {
        case .system:
            if Self.devicePrefersVietnamese { return Locale(identifier: "vi") }
            return Locale.autoupdatingCurrent
        case .english:
            return Locale(identifier: "en")
        case .vietnamese:
            return Locale(identifier: "vi")
        }
    }

    var isVietnamese: Bool {
        resolved.identifier.lowercased().hasPrefix("vi")
    }

    /// Values for the official dsh native-shell locale bridge.
    var webBootstrap: (languages: [String], preference: String?) {
        switch self {
        case .system:
            return (Self.preferredLanguageTags, nil)
        case .english:
            return (["en"], "en")
        case .vietnamese:
            return (["vi", "en"], "vi")
        }
    }

    static var devicePrefersVietnamese: Bool {
        preferredLanguageTags.contains { $0.lowercased() == "vi" || $0.lowercased().hasPrefix("vi-") }
    }

    static var preferredLanguageTags: [String] {
        Locale.preferredLanguages
    }
}

@MainActor
final class LanguageSettings: ObservableObject {
    static let languageKey = "appLanguage"
    static let showOverflowKey = "showOverflowButton"
    static let gestureHintKey = "didShowGestureHint"

    @Published var language: AppLanguage {
        didSet { UserDefaults.standard.set(language.rawValue, forKey: Self.languageKey) }
    }

    /// The ⋯ button is hidden by default; open the menu with a three-finger swipe down or a two-finger long-press.
    @Published var showOverflowButton: Bool {
        didSet { UserDefaults.standard.set(showOverflowButton, forKey: Self.showOverflowKey) }
    }

    @Published var didShowGestureHint: Bool {
        didSet { UserDefaults.standard.set(didShowGestureHint, forKey: Self.gestureHintKey) }
    }

    init() {
        let stored = UserDefaults.standard.string(forKey: Self.languageKey) ?? AppLanguage.system.rawValue
        language = AppLanguage(rawValue: stored) ?? .system
        // Default off — only true when the user has turned the toggle on.
        showOverflowButton = UserDefaults.standard.object(forKey: Self.showOverflowKey) as? Bool ?? false
        didShowGestureHint = UserDefaults.standard.bool(forKey: Self.gestureHintKey)
    }
}

enum L10n {
    static func text(_ key: String, locale: Locale = AppLanguage.currentResolved) -> String {
        String(localized: String.LocalizationValue(key), locale: locale)
    }

    static func format(_ key: String, _ arguments: CVarArg..., locale: Locale = AppLanguage.currentResolved) -> String {
        String(format: text(key, locale: locale), locale: locale, arguments: arguments)
    }
}

extension AppLanguage {
    static var currentResolved: Locale {
        let stored = UserDefaults.standard.string(forKey: LanguageSettings.languageKey) ?? AppLanguage.system.rawValue
        return (AppLanguage(rawValue: stored) ?? .system).resolved
    }
}
