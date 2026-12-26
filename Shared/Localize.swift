import Foundation

/// A text in the language of the app (Shared/nl.lproj). Texts that go straight into a SwiftUI view, like
/// Text("Income"), are looked up by SwiftUI; everything that is a String first goes through this.
func L(_ text: String.LocalizationValue) -> String {
    String(localized: text, bundle: textBundle)
}

/// Where the texts come from. The widget changes it to the language that was chosen in the app.
var textBundle = Bundle.main

extension String {
    /// For a fixed text that is stored or listed in English, like the names of the icon groups.
    var localizedText: String {
        Bundle.main.localizedString(forKey: self, value: self, table: nil)
    }
}

/// The language of the app. iOS reads this list when the app starts, so a change shows after opening it again.
enum AppLanguage: String, CaseIterable, Identifiable {
    case automatic = "", english = "en", dutch = "nl"

    var id: String { rawValue }

    /// Every language in its own words, so you can always find yours.
    var title: String {
        switch self {
        case .automatic: return L("Same as iPhone")
        case .english: return "English"
        case .dutch: return "Nederlands"
        }
    }

    private static let key = "AppleLanguages"

    /// Only what was chosen in Budget: `UserDefaults.standard` would also return the iPhone's own list.
    static var chosen: AppLanguage {
        guard let id = Bundle.main.bundleIdentifier,
              let own = UserDefaults.standard.persistentDomain(forName: id)?[key] as? [String],
              let first = own.first else { return .automatic }
        return allCases.first { $0 != .automatic && first.hasPrefix($0.rawValue) } ?? .automatic
    }

    static func choose(_ language: AppLanguage) {
        if language == .automatic {
            UserDefaults.standard.removeObject(forKey: key)
        } else {
            UserDefaults.standard.set([language.rawValue], forKey: key)
        }
    }
}
