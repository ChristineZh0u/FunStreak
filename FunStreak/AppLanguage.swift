import Foundation

/// The language the user picked in Settings. `system` follows the device.
enum AppLanguage: String, CaseIterable, Identifiable {
    case system
    case en
    case zhHans = "zh-Hans"

    var id: String { rawValue }

    /// Shown in its own language so it can be found even when the app is in the wrong one.
    var nativeName: String {
        switch self {
        case .system: "Follow system / 跟随系统"
        case .en: "English"
        case .zhHans: "简体中文"
        }
    }

    /// Folder with the compiled strings for this language. `.main` follows the device.
    var bundle: Bundle {
        guard self != .system,
              let path = Bundle.main.path(forResource: rawValue, ofType: "lproj"),
              let bundle = Bundle(path: path) else { return .main }
        return bundle
    }

    /// The chosen language with this phone's own region and 12/24-hour setting: Chinese on a 24-hour US phone shows
    /// "17:00", English on a phone in China keeps its region. `Locale(identifier: "zh-Hans")` alone dropped both.
    var locale: Locale {
        guard self != .system else { return .current }
        var c = Locale.Components(locale: .current)
        var language = Locale.Language.Components(identifier: rawValue)
        language.region = Locale.current.region
        c.languageComponents = language
        c.hourCycle = Locale.current.hourCycle
        return Locale(components: c)
    }
}

/// The one place every user-facing string goes through, so a language change
/// reaches Text, plurals, accessibility labels and strings built in the model alike.
enum L10n {
    static let storageKey = "appLanguage"

    static var current: AppLanguage {
        AppLanguage(rawValue: UserDefaults.standard.string(forKey: storageKey) ?? "") ?? .system
    }

    /// True when the app shows Simplified Chinese (chosen, or following a Chinese device).
    static var isChinese: Bool {
        switch current {
        case .zhHans: true
        case .en: false
        case .system: Locale.preferredLanguages.first?.hasPrefix("zh") ?? false
        }
    }

    static func string(_ value: String.LocalizationValue, language: AppLanguage? = nil) -> String {
        let language = language ?? current
        return String(localized: value, bundle: language.bundle, locale: language.locale)
    }
}

/// Short name for `L10n.string`, used by every view and model.
func tr(_ value: String.LocalizationValue) -> String { L10n.string(value) }

/// Dates shown in the chosen app language (the in-app setting, not the device), for strings built outside a view's
/// `\.locale` environment, such as "Starts Fri, Dec 4" inside a translated sentence.
enum DateText {
    static func shortDay(_ date: Date, language: AppLanguage = L10n.current, timeZone: TimeZone = .current) -> String {
        var style = Date.FormatStyle.dateTime.weekday(.abbreviated).month(.abbreviated).day().locale(language.locale)
        style.timeZone = timeZone
        return date.formatted(style)
    }

    static func shortDay(_ day: LocalDay, language: AppLanguage = L10n.current, timeZone: TimeZone = .current) -> String {
        shortDay(day.start(in: timeZone), language: language, timeZone: timeZone)
    }
}

extension DateText {
    /// "11:05 PM" / "23:05" in the app language.
    static func shortTime(_ date: Date, language: AppLanguage = L10n.current, timeZone: TimeZone = .current) -> String {
        var style = Date.FormatStyle(date: .omitted, time: .shortened).locale(language.locale)
        style.timeZone = timeZone
        return date.formatted(style)
    }
}

/// Times of day shown in the chosen app language.
enum TimeText {
    static func minutes(_ minutes: Int) -> String {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        let date = c.date(from: DateComponents(year: 2026, month: 1, day: 1, hour: minutes / 60, minute: minutes % 60))!
        let f = DateFormatter()
        f.calendar = c
        f.timeZone = c.timeZone
        f.locale = L10n.current.locale
        f.timeStyle = .short
        f.dateStyle = .none
        return f.string(from: date)
    }
}
