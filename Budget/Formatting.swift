import Foundation

enum AppFormat {
    static let hidesAmountsKey = "hidesAmounts"
    /// Shows dots instead of amounts, for when someone looks along. Kept here, because it's read for
    /// every amount on the screen.
    static var hidesAmounts = UserDefaults.standard.bool(forKey: hidesAmountsKey) {
        didSet { UserDefaults.standard.set(hidesAmounts, forKey: hidesAmountsKey) }
    }
    static let hiddenAmount = "•••"

    /// For text that leaves the app (Siri, a payment request): with the real amounts.
    @MainActor
    static func withAmounts<Result>(_ make: @MainActor () throws -> Result) rethrows -> Result {
        let hidden = hidesAmounts
        guard hidden else { return try make() }
        hidesAmounts = false
        defer { hidesAmounts = hidden }
        return try make()
    }

    /// Follows the device's language and region settings.
    static var locale: Locale { .autoupdatingCurrent }

    /// Currency of the device's region, falling back to euro.
    static var currencyCode: String { Locale.current.currency?.identifier ?? "EUR" }

    /// Short symbol for the currency, e.g. "€" or "$".
    static var currencySymbol: String {
        let symbol = Decimal(0).formatted(.currency(code: currencyCode).locale(locale))
            .filter { !$0.isNumber && $0 != "." && $0 != "," && !$0.isWhitespace }
        return symbol.isEmpty ? currencyCode : symbol
    }

    /// e.g. "20 Nov – 19 Dec", with the year added when it isn't the current year.
    static func periodTitle(start: Date, lastDay: Date) -> String {
        let calendar = Calendar.current
        let from = start.formatted(.dateTime.day().month(.abbreviated).locale(locale))
        var to = lastDay.formatted(.dateTime.day().month(.abbreviated).locale(locale))
        if calendar.component(.year, from: lastDay) != calendar.component(.year, from: .now) {
            to += " \(calendar.component(.year, from: lastDay))"
        }
        return "\(from) – \(to)"
    }
}

extension Decimal {
    /// Reads a stored amount (Double) as an exact amount, rounded to cents.
    init(money value: Double) {
        guard value.isFinite else {
            self = 0
            return
        }
        self = Decimal(value).roundedToCents
    }

    /// For storage and for APIs that need a Double (charts, progress bars, Siri).
    var double: Double { NSDecimalNumber(decimal: self).doubleValue }

    /// Rounded to whole cents; halves go away from zero.
    var roundedToCents: Decimal { rounded(scale: 2) }

    func rounded(scale: Int, mode: NSDecimalNumber.RoundingMode = .plain) -> Decimal {
        var value = self
        var result = Decimal()
        NSDecimalRound(&result, &value, scale, mode)
        return result
    }

    /// Formatted as currency, e.g. "€12.50"
    var asCurrency: String {
        AppFormat.hidesAmounts ? AppFormat.hiddenAmount : realCurrency
    }

    /// Also when amounts are hidden.
    var realCurrency: String {
        formatted(.currency(code: AppFormat.currencyCode).locale(AppFormat.locale))
    }

    /// Plain number for a text field, e.g. "12.50"
    var editableAmount: String {
        formatted(.number.precision(.fractionLength(2)).grouping(.never).locale(AppFormat.locale))
    }

    /// Text field value: empty for 0.
    var editableAmountOrEmpty: String {
        self == 0 ? "" : editableAmount
    }

    /// Share of `total` (0 when total is 0), e.g. for progress bars.
    func fraction(of total: Decimal) -> Double {
        total == 0 ? 0 : (self / total).double
    }
}

extension String {
    /// Reads "12,50", "12.5", "€ 12", "1.500" or "1.234,56" as an amount.
    /// A separator followed by exactly three digits is treated as a thousands separator.
    /// Returns nil for empty or invalid input.
    var amountValue: Decimal? {
        let kept = filter { $0.isNumber || $0 == "," || $0 == "." }
        guard !kept.isEmpty else { return nil }

        var normalized = kept
        if let lastSeparator = kept.lastIndex(where: { $0 == "," || $0 == "." }) {
            let fraction = String(kept[kept.index(after: lastSeparator)...])
            let wholePart = String(kept[..<lastSeparator].filter { $0.isNumber })
            if fraction.isEmpty {
                normalized = wholePart
            } else if fraction.count == 3 {
                normalized = wholePart + fraction
            } else {
                normalized = wholePart + "." + fraction
            }
        }
        guard let value = Decimal(string: normalized, locale: Locale(identifier: "en_US_POSIX")),
              !value.isNaN, value >= 0 else { return nil }
        return value.roundedToCents
    }

    /// Amount greater than zero, or nil.
    var parsedAmount: Decimal? {
        guard let value = amountValue, value > 0 else { return nil }
        return value
    }

    /// Empty means 0; invalid input gives nil.
    var parsedNonNegativeAmount: Decimal? {
        if trimmingCharacters(in: .whitespaces).isEmpty { return 0 }
        return amountValue
    }

    var capitalizedFirst: String {
        prefix(1).uppercased() + dropFirst()
    }
}

extension Date {
    /// "Today", "Yesterday" or e.g. "Monday, November 23"
    var dayTitle: String {
        let calendar = Calendar.current
        if calendar.isDateInToday(self) { return "Today" }
        if calendar.isDateInYesterday(self) { return "Yesterday" }
        return formatted(.dateTime.weekday(.wide).day().month(.wide).locale(AppFormat.locale)).capitalizedFirst
    }

    /// e.g. "Fri 19 Dec"
    var shortDayTitle: String {
        formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).locale(AppFormat.locale))
    }
}
