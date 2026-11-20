import Foundation
import MirzaCore

/// The languages the user speaks in a dictation.
enum LanguageChoice: String, CaseIterable {
    case both, persian, english

    var hints: [String] {
        switch self {
        case .both: return ["fa", "en"]
        case .persian: return ["fa"]
        case .english: return ["en"]
        }
    }

    var title: String {
        switch self {
        case .both: return "فارسی و انگلیسی"
        case .persian: return "فقط فارسی"
        case .english: return "فقط انگلیسی"
        }
    }
}

/// The user's choices, kept in the app's defaults.
struct AppSettings {
    static let cleanupKey = "cleanup_mode"
    static let languagesKey = "languages"
    static let idleMinutesKey = "idle_minutes"
    static let idleMinuteChoices = [5, 15, 60]
    static let defaultIdleMinutes = 5

    let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// Text cleanup after a dictation: fast unless the user chose otherwise.
    var cleanup: CleanupMode {
        defaults.string(forKey: AppSettings.cleanupKey).flatMap(CleanupMode.init(rawValue:)) ?? .speed
    }

    var languages: LanguageChoice {
        defaults.string(forKey: AppSettings.languagesKey).flatMap(LanguageChoice.init(rawValue:)) ?? .both
    }

    /// The dictation session turns itself off after this long without a dictation.
    var idleTimeout: TimeInterval {
        let minutes = defaults.integer(forKey: AppSettings.idleMinutesKey)
        return TimeInterval((AppSettings.idleMinuteChoices.contains(minutes) ? minutes : AppSettings.defaultIdleMinutes) * 60)
    }
}
