import Foundation
import SwiftData

/// Payments and balances in another currency, turned into yours with the daily rates of the
/// European Central Bank (via frankfurter.dev, free and without an account). Only the names of the
/// currencies and a date are sent, nothing about you or your payments.
@MainActor
enum ExchangeRates {
    /// "USD>EUR" → day ("2026-12-24") → rate.
    typealias Table = [String: [String: Double]]
    private static let key = "exchangeRates"

    static var stored: Table {
        guard let data = UserDefaults.standard.data(forKey: key) else { return [:] }
        return (try? JSONDecoder().decode(Table.self, from: data)) ?? [:]
    }

    /// The rate of the latest working day up to `date` (or the first one after it).
    nonisolated static func rate(from: String, to: String, on date: Date, in table: Table) -> Double? {
        if from == to { return 1 }
        guard let days = table[from + ">" + to], !days.isEmpty else { return nil }
        let wanted = BankDates.dayString(date)
        let sorted = days.keys.sorted()
        return (sorted.last { $0 <= wanted } ?? sorted.first).flatMap { days[$0] }
    }

    nonisolated static func convert(_ amount: Decimal, from: String, to: String, on date: Date, in table: Table) -> Decimal? {
        rate(from: from, to: to, on: date, in: table).map { (amount * Decimal($0)).roundedToCents }
    }

    /// The currency everything is counted in: the one the app shows, as long as one of your accounts
    /// has it. Otherwise (say, a phone set to another region) the one most of your accounts have.
    nonisolated static func home(accounts: [String], shown: String) -> String {
        let known = accounts.map { $0.uppercased() }.filter { $0.count == 3 && $0 != "XXX" }
        if known.isEmpty || known.contains(shown) { return shown }
        let counts = Dictionary(grouping: known) { $0 }.mapValues(\.count)
        return counts.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key ?? shown
    }

    static func home(context: ModelContext) -> String {
        let accounts = ((try? context.fetch(FetchDescriptor<BankAccountLink>())) ?? []).filter(\.isEnabled)
        return home(accounts: accounts.map(\.currency), shown: AppFormat.currencyCode)
    }

    private struct Answer: Decodable {
        let rates: [String: [String: Double]]
    }

    /// Gets the rates that are needed and not known yet. Without internet the known ones are used.
    static func load(_ currencies: Set<String>, to home: String, from start: Date) async -> Table {
        var table = stored
        let today = BankDates.dayString(.now)
        let first = BankDates.dayString(Calendar.current.date(byAdding: .day, value: -7, to: start) ?? start)
        for currency in currencies where currency != home && currency.count == 3 {
            let pair = currency + ">" + home
            let days = table[pair] ?? [:]
            // Known from a week before the first payment until today (weekends have no rate).
            if let oldest = days.keys.min(), oldest <= BankDates.dayString(start), checked[pair] == today { continue }
            var components = URLComponents(string: "https://api.frankfurter.dev/v1/\(first)..\(today)")
            components?.queryItems = [URLQueryItem(name: "base", value: currency), URLQueryItem(name: "symbols", value: home)]
            guard let url = components?.url else { continue }
            var request = URLRequest(url: url)
            request.timeoutInterval = 8
            guard let (data, response) = try? await URLSession.shared.data(for: request),
                  (response as? HTTPURLResponse)?.statusCode == 200,
                  let answer = try? JSONDecoder().decode(Answer.self, from: data) else { continue }
            let fresh = answer.rates.compactMapValues { $0[home] }
            guard !fresh.isEmpty else { continue }
            table[pair] = days.merging(fresh) { old, _ in old }
            checked[pair] = today
        }
        if let data = try? JSONEncoder().encode(table) {
            UserDefaults.standard.set(data, forKey: key)
        }
        return table
    }

    /// The day each pair was last asked for.
    private static var checked: [String: String] {
        get { UserDefaults.standard.dictionary(forKey: "exchangeRatesChecked") as? [String: String] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: "exchangeRatesChecked") }
    }

    // MARK: Payments

    /// The payments in your own currency. One without a known rate keeps its own amount for now;
    /// `repair` puts that right at a later sync.
    nonisolated static func inHomeCurrency(_ transactions: [FetchedTransaction], home: String, table: Table) -> [FetchedTransaction] {
        transactions.map { item in
            let currency = item.currency.uppercased()
            guard currency.count == 3, currency != "XXX", currency != home else { return item }
            let amount = convert(item.amount, from: currency, to: home, on: item.date, in: table)
            return item.converted(to: amount ?? item.amount, from: currency)
        }
    }

    /// Payments added while their rate wasn't known, or before the app looked at currencies.
    static func repair(with transactions: [FetchedTransaction], context: ModelContext) {
        let foreign = Dictionary(transactions.filter { !$0.originalCurrency.isEmpty && $0.amount != $0.originalAmount }
            .map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        guard !foreign.isEmpty else { return }
        for expense in (try? context.fetch(FetchDescriptor<Expense>())) ?? [] where !expense.externalID.isEmpty {
            guard let item = foreign[expense.pendingInfo?.id ?? expense.externalID] else { continue }
            if expense.money == item.originalAmount && !expense.hasParts { expense.money = item.amount }
            expense.originalCurrency = item.originalCurrency
            expense.originalMoney = item.originalAmount
        }
        context.saveOrReport()
    }
}

extension Decimal {
    /// In another currency than yours, e.g. "US$ 12,00".
    func formatted(currency code: String) -> String {
        AppFormat.hidesAmounts ? AppFormat.hiddenAmount : formatted(.currency(code: code).locale(AppFormat.locale))
    }
}
