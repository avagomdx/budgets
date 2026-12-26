import Foundation
import SwiftData

/// A bank payment from the past, kept only for the spending history and budget suggestions.
/// It never counts towards a period's budget or what's left: those use your expenses.
struct HistoryPayment: Codable, Identifiable, Equatable {
    let id: String
    var date: Date
    var amount: Decimal
    /// The payee as the bank showed it.
    var name: String
    var details: String
    var account: String
    /// Merchant category code (ISO 18245), empty when the bank didn't send one.
    var mcc: String

    var merchantKey: String { MerchantKey.make(name) }
    /// What the categoriser looks at.
    var text: String { name + " " + details }
}

/// Your bank payments of the past months, stored in a file on this iPhone (Application Support/
/// SpendingHistory.json), not in the database. Filled right after you connect a bank (banks often
/// give a year or more in the first hour) and topped up by every sync.
@MainActor
@Observable
final class SpendingHistory {
    static let shared = SpendingHistory()

    private struct Stored: Codable {
        var payments: [HistoryPayment] = []
        /// Merchants you said aren't spending in any category (e.g. a transfer to a friend).
        var excludedMerchants: Set<String> = []
        /// The history is complete from this day on.
        var coveredFrom: Date?
        var lastLongFetch: Date?
    }

    private var stored = Stored()
    /// Changes whenever the history changes, so screens can recompute.
    private(set) var version = 0

    var payments: [HistoryPayment] { stored.payments }
    var excludedMerchants: Set<String> { stored.excludedMerchants }
    var coveredFrom: Date? { stored.coveredFrom }
    var lastLongFetch: Date? { stored.lastLongFetch }

    private static var fileURL: URL {
        URL.applicationSupportDirectory.appending(path: "SpendingHistory.json")
    }

    private init() {
        load()
    }

    private func load() {
        guard let data = try? Data(contentsOf: Self.fileURL),
              let decoded = try? JSONDecoder().decode(Stored.self, from: data) else { return }
        stored = decoded
    }

    private func save() {
        version += 1
        do {
            try FileManager.default.createDirectory(at: URL.applicationSupportDirectory, withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(stored)
            try data.write(to: Self.fileURL, options: [.atomic, .completeFileProtection])
        } catch {
            SaveProblem.shared.message = L("The spending history couldn't be saved: \(error.localizedDescription)")
        }
    }

    // MARK: Adding payments

    /// Adds booked payments from a fetch that started on `from`. Only money going out to others:
    /// no transfers between your own accounts, no ATM withdrawals.
    func merge(_ transactions: [FetchedTransaction], ownIBANs: Set<String>, from: Date) {
        var byID = Dictionary(stored.payments.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for transaction in transactions where transaction.isDebit && !transaction.isPending {
            guard !ownIBANs.contains(transaction.counterpartyIBAN), !CashWallet.isWithdrawal(transaction) else { continue }
            byID[transaction.id] = HistoryPayment(id: transaction.id, date: transaction.date, amount: transaction.amount,
                                                  name: transaction.counterparty, details: transaction.details,
                                                  account: transaction.accountName, mcc: transaction.mcc)
        }
        stored.payments = byID.values.sorted { $0.date > $1.date }
        if let start = Self.coverageStart(of: transactions, requestedFrom: from) {
            stored.coveredFrom = min(stored.coveredFrom ?? start, start)
        }
        save()
    }

    /// From which day a fetch is complete: per account its earliest payment (a bank may give less
    /// than was asked for), and of those the latest, so no account has a gap. Never before `from`.
    nonisolated static func coverageStart(of transactions: [FetchedTransaction], requestedFrom from: Date) -> Date? {
        let byAccount = Dictionary(grouping: transactions, by: \.accountName)
        // An account with only a few payments (a savings account) says little about how far back
        // the bank goes: leave it out, unless that's all there is.
        let busy = byAccount.values.filter { $0.count >= 5 }
        let earliestPerAccount = (busy.isEmpty ? Array(byAccount.values) : busy).compactMap { $0.map(\.date).min() }
        guard let latest = earliestPerAccount.max() else { return nil }
        return Calendar.current.startOfDay(for: max(latest, from))
    }

    /// Fetches as far back as your banks allow. Right after connecting a bank that's often a year
    /// or more; later, many banks give only the last 90 days. Returns the first day now covered.
    @discardableResult
    func fetchLongHistory(context: ModelContext) async throws -> Date? {
        let wanted = Calendar.current.date(byAdding: .year, value: -2, to: .now) ?? .now
        let fetched = try await BankLink.fetchTransactions(context: context, from: wanted, longest: true)
        stored.lastLongFetch = .now
        merge(fetched.transactions, ownIBANs: fetched.ownIBANs, from: wanted)
        return stored.coveredFrom
    }

    // MARK: Your decisions

    /// "This merchant isn't spending in any category": its payments no longer count or need checking.
    func exclude(merchant key: String) {
        guard !key.isEmpty else { return }
        stored.excludedMerchants.insert(key)
        save()
    }

    func include(merchant key: String) {
        stored.excludedMerchants.remove(key)
        save()
    }

    /// Lets screens recompute (e.g. after you changed a shop type).
    func touch() {
        version += 1
    }

    /// Removes everything (Settings → reset).
    func clear() {
        stored = Stored()
        save()
    }
}
