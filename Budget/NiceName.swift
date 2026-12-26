import Foundation

/// Payees as a bank writes them, made readable: "Vattenfall Klantenservice N.V. Algemeen Doorlopend
/// Incassant" → "Vattenfall Klantenservice". Only for showing; the bank's own name stays stored,
/// because that's how shops are recognised.
enum NiceName {
    /// Left out wherever they are.
    private static let phrases = [
        "algemeen doorlopend incassant", "doorlopend incassant", "europese incasso", "sepa incasso",
        "sepa overboeking", "algemene incasso", "incasso algemeen doorlopend", "eenmalige incasso",
        "betaalautomaat", "geldautomaat betaling", "apple pay", "google pay", "contactless", "via mollie",
        "by mollie", "via adyen", "via stripe", "stichting mollie payments", "mollie payments",
    ]
    /// Payment companies in front of the shop: "CCV*Bakery".
    private static let prefixes = ["ccv*", "sumup *", "sumup*", "zettle_*", "zettle *", "izettle*", "paypal *", "paypal*",
                                   "sq *", "bck*", "bea,", "bea "]
    /// At the end of a company name.
    private static let endings: Set<String> = ["bv", "b.v", "b.v.", "nv", "n.v", "n.v.", "inc", "inc.", "ltd", "ltd.",
                                               "gmbh", "s.a.r.l.", "sarl"]

    static func make(_ text: String) -> String {
        var name = text.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in prefixes where name.lowercased().hasPrefix(prefix) {
            name = String(name.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
        }
        for phrase in phrases {
            name = name.replacingOccurrences(of: phrase, with: " ", options: .caseInsensitive)
        }
        var words = name.split(whereSeparator: { $0.isWhitespace || $0 == "|" }).map(String.init)
        // Shop numbers, terminal codes and company forms at the end.
        while words.count > 1, let last = words.last, isEnding(last) {
            words.removeLast()
        }
        guard !words.isEmpty else { return text }
        let isShouting = !words.joined().contains(where: \.isLowercase)
        let result = words.map { isShouting ? calm($0) : $0 }.joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: " ,-/*:"))
        return result.isEmpty ? text : result
    }

    private static func isEnding(_ word: String) -> Bool {
        if endings.contains(word.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ","))) { return true }
        let digits = word.filter(\.isNumber).count
        // "1234", "#12", "T0093": mostly digits. Short ones can be part of the name ("Studio 54").
        return digits >= 3 && digits * 2 >= word.count || word.allSatisfy { !$0.isLetter && !$0.isNumber }
    }

    /// "HEIJN" → "Heijn"; short ones stay ("NS", "HEMA" is a name people know in capitals).
    private static func calm(_ word: String) -> String {
        word.count <= 4 ? word : word.prefix(1).uppercased() + word.dropFirst().lowercased()
    }
}

extension Expense {
    /// What it's called everywhere in the app: the name you gave the shop, or the bank's name made
    /// readable, or what you typed yourself.
    var title: String {
        if !shownName.isEmpty { return shownName }
        guard !note.isEmpty else { return category?.name ?? L("Payment") }
        if note == MerchantKey.namelessTitle { return note.localizedText }
        return source == "bank" && !namedByYou ? NiceName.make(note) : note
    }

    /// Found by a name, your note, the category, or an amount ("3,27" or "3.2").
    func matches(_ query: String) -> Bool {
        let text = query.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return true }
        return [title, note, memo, accountName, categoryText ?? ""].contains { $0.localizedCaseInsensitiveContains(text) }
            || PaymentSearch.matches(money, text)
    }
}

extension IncomingPayment {
    func matches(_ query: String) -> Bool {
        let text = query.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return true }
        return [name, details, kindText ?? ""].contains { $0.localizedCaseInsensitiveContains(text) }
            || PaymentSearch.matches(money, text)
    }
}

enum PaymentSearch {
    /// Whether an amount starts with what you typed. "3,27", "€ 3.27" and "3" all find 3.27.
    static func matches(_ amount: Decimal, _ query: String) -> Bool {
        guard !query.contains(where: \.isLetter), query.contains(where: \.isNumber) else { return false }
        let typed = String(query.filter { $0.isNumber || $0 == "," || $0 == "." }).replacingOccurrences(of: ",", with: ".")
        let cents = NSDecimalNumber(decimal: (abs(amount) * 100).rounded(scale: 0)).intValue
        return String(format: "%d.%02d", cents / 100, cents % 100).hasPrefix(typed)
    }
}
