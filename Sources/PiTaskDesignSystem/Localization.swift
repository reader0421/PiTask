import Foundation

/// Lightweight, SwiftPM-safe bilingual localization (`zh-Hans` / `en`).
/// Automatically follows macOS preferred language (Chinese on Chinese macOS) and supports explicit override.
public enum PiTaskLanguage: String, Codable, Sendable, CaseIterable {
    case system
    case zhHans = "zh-Hans"
    case en
}

public enum L10n {
    private static let defaultsKey = "PiTask.PreferredLanguage"

    public static var preferredLanguage: PiTaskLanguage {
        get {
            if let raw = UserDefaults.standard.string(forKey: defaultsKey),
               let lang = PiTaskLanguage(rawValue: raw)
            {
                return lang
            }
            return .system
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: defaultsKey)
        }
    }

    public static var isChinese: Bool {
        switch preferredLanguage {
        case .zhHans:
            return true
        case .en:
            return false
        case .system:
            return Locale.preferredLanguages.first?.lowercased().hasPrefix("zh") ?? true
        }
    }

    /// Returns `zh` when active language is Simplified Chinese, otherwise `en`.
    public static func t(_ zh: String, _ en: String) -> String {
        isChinese ? zh : en
    }
}
