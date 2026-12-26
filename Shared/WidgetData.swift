import Foundation

/// The numbers of Home that the widget shows. The app writes them, the widget only reads them.
struct WidgetData: Codable, Equatable {
    struct Budget: Codable, Equatable, Identifiable {
        let name: String
        let icon: String
        let red: Double
        let green: Double
        let blue: Double
        /// Formatted, e.g. "€ 107.75 left".
        let text: String
        /// Spent of the budget, from 0 to 1.
        let fraction: Double
        let isOver: Bool
        var id: String { name }
    }

    /// "Left at payday" or "Short at payday".
    let title: String
    let amount: String
    let isShort: Bool
    /// What you can spend a day, formatted. Nil when there's nothing left.
    let perDay: String?
    let periodStart: Date
    let payday: Date
    let budgets: [Budget]
    let updated: Date
    /// The language of the app, which can be another one than that of the iPhone.
    var language: String? = Bundle.main.preferredLocalizations.first

    static let kind = "BudgetWidget"
    private static let key = "widgetData"

    /// AltStore gives an app group its own name when it installs the app, and writes it in both Info.plists.
    static var group: String {
        (Bundle.main.object(forInfoDictionaryKey: "ALTAppGroups") as? [String])?.first ?? "group.com.anthony.budget"
    }

    /// Nil when the app was installed without the shared folder: then there's nothing to share.
    private static var file: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)?
            .appendingPathComponent("widget.json")
    }

    static var isAvailable: Bool { file != nil }

    static func load() -> WidgetData? {
        guard let file, let data = try? Data(contentsOf: file) else { return nil }
        let result = try? JSONDecoder().decode(WidgetData.self, from: data)
        if let language = result?.language, let path = Bundle.main.path(forResource: language, ofType: "lproj"),
           let bundle = Bundle(path: path) {
            textBundle = bundle
        }
        return result
    }

    func save() -> Bool {
        guard let file = Self.file, let data = try? JSONEncoder().encode(self) else { return false }
        return (try? data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])) != nil
    }

    static func delete() {
        if let file { try? FileManager.default.removeItem(at: file) }
    }

    func daysLeft(on date: Date) -> Int {
        let calendar = Calendar.current
        return max(calendar.dateComponents([.day], from: calendar.startOfDay(for: date),
                                           to: calendar.startOfDay(for: payday)).day ?? 0, 0)
    }

    /// How far the period is, from 0 to 1.
    func elapsed(on date: Date) -> Double {
        let total = payday.timeIntervalSince(periodStart)
        return total > 0 ? min(max(date.timeIntervalSince(periodStart) / total, 0), 1) : 0
    }
}
