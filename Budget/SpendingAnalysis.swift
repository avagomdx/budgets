import Foundation
import SwiftData

/// Spending per category per pay period, now and in the past, and budget suggestions from it.
///
/// Two sources:
/// - your expenses (what the app already counts), and
/// - the spending history of earlier bank payments that aren't expenses (only shown here).
/// A history payment counts when its category is certain or likely; an unsure one counts once you
/// confirm it. Your choice becomes a rule for that shop, so later payments are certain.
@MainActor
enum SpendingAnalysis {

    // MARK: Periods

    struct Range: Identifiable, Hashable {
        let start: Date
        /// Start of the next period (exclusive).
        let end: Date
        let isCurrent: Bool

        var id: Date { start }
        var lastDay: Date { Calendar.current.date(byAdding: .day, value: -1, to: end) ?? end }
        var title: String { AppFormat.periodTitle(start: start, lastDay: lastDay) }
        /// e.g. "Nov" (the month most of the period is in).
        var shortTitle: String {
            let middle = start.addingTimeInterval(end.timeIntervalSince(start) / 2)
            return middle.formatted(.dateTime.month(.abbreviated).locale(AppFormat.locale))
        }

        func contains(_ date: Date) -> Bool { date >= start && date < end }
    }

    /// Your pay periods, newest first: the real ones, and before those the ones your payday
    /// would have made (using the payday settings).
    static func ranges(periods: [BudgetPeriod], count: Int = 12, rule: PaydayRule = .saved,
                       now: Date = .now) -> [Range] {
        let real = periods.filter { $0.startDate <= now }.sorted { $0.startDate > $1.startDate }
        var result = real.prefix(count).map {
            Range(start: $0.startDate, end: $0.endDate, isCurrent: $0.contains(now))
        }
        var nextStart: Date
        if let oldest = result.last {
            nextStart = oldest.start
        } else {
            let start = rule.periodStart(containing: now)
            result.append(Range(start: start, end: rule.nextPayday(after: start), isCurrent: true))
            nextStart = start
        }
        let calendar = Calendar.current
        while result.count < count {
            guard let dayBefore = calendar.date(byAdding: .day, value: -1, to: nextStart) else { break }
            let start = rule.periodStart(containing: dayBefore)
            guard start < nextStart else { break }
            result.append(Range(start: start, end: nextStart, isCurrent: false))
            nextStart = start
        }
        return result
    }

    // MARK: Payments

    struct Entry: Identifiable {
        enum Source {
            case expense(Expense)
            case bank(HistoryPayment)
        }

        let id: String
        let date: Date
        let amount: Decimal
        let name: String
        let merchantKey: String
        let source: Source
        let category: BudgetCategory?
        let confidence: AutoCategory.Confidence
        let reason: String

        var isExpense: Bool {
            if case .expense = source { return true }
            return false
        }

        /// Counts towards its category: an expense with a category, or a history payment whose
        /// category is certain or likely.
        var counts: Bool { category != nil && (isExpense || confidence >= .likely) }

        /// A history payment that waits for your OK (unsure, or no category found).
        var needsCheck: Bool { !isExpense && !counts && !merchantKey.isEmpty }
    }

    /// Everything you need to look at spending. Build it once per screen.
    @MainActor
    struct Inputs {
        let expenses: [Expense]
        let categories: [BudgetCategory]
        let rules: [CategoryRule]
        let periods: [BudgetPeriod]
        let fixedKeys: Set<String>
        let plannedIDs: Set<String>
        let history: SpendingHistory

        init(context: ModelContext, expenses: [Expense], categories: [BudgetCategory], periods: [BudgetPeriod],
             history: SpendingHistory = .shared) {
            self.expenses = expenses
            self.categories = categories
            self.periods = periods
            self.history = history
            rules = (try? context.fetch(FetchDescriptor<CategoryRule>())) ?? []
            fixedKeys = FixedCostMatcher.fixedKeys(context: context)
            plannedIDs = Set(((try? context.fetch(FetchDescriptor<PlannedPayment>())) ?? []).map(\.externalID).filter { !$0.isEmpty })
        }

        /// The day from which the numbers are complete: your first period, or the start of the
        /// spending history, whichever is earlier.
        var coveredFrom: Date? {
            [history.coveredFrom, periods.map(\.startDate).min()].compactMap { $0 }.min()
        }

        /// A finished period the app has all payments of.
        func isComplete(_ range: Range) -> Bool {
            guard !range.isCurrent, let coveredFrom else { return false }
            return range.start >= coveredFrom
        }
    }

    /// Classifications are cached: a year of history is a lot of text to look through.
    private static var cache: (signature: String, results: [String: AutoCategory.Classification?]) = ("", [:])

    private static func signature(_ data: Inputs, remembered: [String: BudgetCategory]) -> String {
        let categories = data.categories.map { "\($0.persistentModelID.hashValue):\($0.name)" }.joined(separator: ",")
        let rules = data.rules.map { "\($0.pattern)\($0.limitRaw)\($0.limitMoney)>\($0.category?.persistentModelID.hashValue ?? 0)" }.joined(separator: ",")
        let memory = remembered.map { "\($0.key)>\($0.value.persistentModelID.hashValue)" }.sorted().joined(separator: ",")
        let shopTypes = MerchantCodes.choices.map { "\($0.key)>\($0.value)" }.sorted().joined(separator: ",")
        return [categories, rules, memory, shopTypes, "\(data.history.version)"].joined(separator: "|")
    }

    /// Shops you put in a category yourself: your checked bank expenses.
    static func remembered(from expenses: [Expense]) -> [String: BudgetCategory] {
        var result: [String: BudgetCategory] = [:]
        for expense in expenses.sorted(by: { $0.date < $1.date })
        where expense.source == "bank" && !expense.needsReview && !expense.hasParts {
            if let category = expense.category {
                let key = MerchantKey.make(expense.note)
                if !key.isEmpty { result[key] = category }
            }
        }
        return result
    }

    /// All payments in a period: your expenses, plus history payments that aren't expenses,
    /// fixed costs, planned payments, or removed by you.
    static func entries(in range: Range, data: Inputs) -> [Entry] {
        let remembered = remembered(from: data.expenses)
        let signature = signature(data, remembered: remembered)
        if cache.signature != signature {
            cache = (signature, [:])
        }

        var result: [Entry] = []
        // Your own names for shops.
        var names: [String: String] = [:]
        for expense in data.expenses where !expense.shownName.isEmpty { names[MerchantKey.make(expense.note)] = expense.shownName }
        var expenseIDs: Set<String> = []
        for expense in data.expenses {
            if !expense.externalID.isEmpty { expenseIDs.insert(expense.externalID) }
            guard range.contains(expense.date) else { continue }
            // One entry per category it counts for, with what counts there.
            for (index, share) in expense.countedShares.enumerated() {
                result.append(Entry(id: "expense-\(expense.persistentModelID.hashValue)-\(index)", date: expense.date,
                                    amount: share.amount, name: expense.title,
                                    merchantKey: MerchantKey.make(expense.note),
                                    source: .expense(expense), category: share.category, confidence: .certain,
                                    reason: L("Expense")))
            }
        }

        let dismissed = BankSync.dismissedValues
        let excluded = data.history.excludedMerchants
        for payment in data.history.payments where range.contains(payment.date) {
            let key = payment.merchantKey
            guard !expenseIDs.contains(payment.id), !dismissed.contains(payment.id),
                  !data.plannedIDs.contains(payment.id), !data.fixedKeys.contains(key),
                  !excluded.contains(key) else { continue }
            let classification: AutoCategory.Classification?
            if let cached = cache.results[payment.id] {
                classification = cached
            } else {
                classification = AutoCategory.classify(text: payment.text, mcc: payment.mcc, amount: payment.amount, in: data.categories,
                                                       rules: data.rules, remembered: remembered)
                cache.results[payment.id] = classification
            }
            result.append(Entry(id: "bank-" + payment.id, date: payment.date, amount: payment.amount,
                                name: names[key] ?? NiceName.make(payment.name), merchantKey: key, source: .bank(payment),
                                category: classification?.category,
                                confidence: classification?.confidence ?? .unsure,
                                reason: classification?.reason ?? L("No category found")))
        }
        return result.sorted { $0.date > $1.date }
    }

    // MARK: Totals

    struct Total {
        var counted: Decimal = 0
        var toCheck: Decimal = 0
        var toCheckCount = 0
    }

    static func total(for category: BudgetCategory, in entries: [Entry]) -> Total {
        let id = category.persistentModelID
        var total = Total()
        for entry in entries where entry.category?.persistentModelID == id {
            if entry.counts {
                total.counted += entry.amount
            } else if entry.needsCheck {
                total.toCheck += entry.amount
                total.toCheckCount += 1
            }
        }
        return total
    }

    // MARK: Suggestions

    struct Suggestion: Equatable {
        /// The suggested budget: the median, rounded up.
        let amount: Decimal
        let low: Decimal
        let high: Decimal
        /// How many finished periods it's based on.
        let periodCount: Int
        /// Payments in those periods still waiting for your OK (they'd make the suggestion better).
        let toCheckCount: Int
    }

    /// The median of what you spent in the last 2 to 6 finished periods the app has all payments
    /// of, rounded up to € 5 (from € 100: € 10). The median, so one expensive month doesn't count heavily.
    static func suggestion(for category: BudgetCategory, data: Inputs, ranges: [Range]) -> Suggestion? {
        suggestions(for: [category], data: data, ranges: ranges)[category.persistentModelID]
    }

    /// Suggestions for several categories (looks at each period once).
    static func suggestions(for categories: [BudgetCategory], data: Inputs,
                            ranges: [Range]) -> [PersistentIdentifier: Suggestion] {
        let complete = Array(ranges.filter { data.isComplete($0) }.prefix(6))
        guard complete.count >= 2 else { return [:] }
        let periodEntries = complete.map { entries(in: $0, data: data) }
        var result: [PersistentIdentifier: Suggestion] = [:]
        for category in categories {
            let totals = periodEntries.map { total(for: category, in: $0) }
            let values = totals.map(\.counted)
            result[category.persistentModelID] = Suggestion(
                amount: roundUp(median(values)), low: values.min() ?? 0, high: values.max() ?? 0,
                periodCount: complete.count, toCheckCount: totals.reduce(0) { $0 + $1.toCheckCount })
        }
        return result
    }

    nonisolated static func median(_ values: [Decimal]) -> Decimal {
        let sorted = values.sorted()
        guard !sorted.isEmpty else { return 0 }
        let middle = sorted.count / 2
        return sorted.count % 2 == 0 ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[middle]
    }

    /// Up to the next € 5, or € 10 from € 100.
    nonisolated static func roundUp(_ value: Decimal) -> Decimal {
        guard value > 0 else { return 0 }
        let step: Decimal = value >= 100 ? 10 : 5
        return ((value / step).rounded(scale: 0, mode: .up)) * step
    }

    // MARK: Your choices

    /// "Payments to this shop belong to this category": becomes a rule, so history and future
    /// bank payments are put there for certain.
    static func assign(merchant key: String, to category: BudgetCategory, context: ModelContext) {
        guard !key.isEmpty else { return }
        let rules = (try? context.fetch(FetchDescriptor<CategoryRule>())) ?? []
        for rule in rules where rule.pattern == key {
            context.delete(rule)
        }
        let rule = CategoryRule(pattern: key)
        context.insert(rule)
        rule.category = category
        context.saveOrReport()
        SpendingHistory.shared.include(merchant: key)
    }

    /// "This shop isn't spending in any category": its history payments stop counting.
    static func exclude(merchant key: String, context: ModelContext) {
        guard !key.isEmpty else { return }
        let rules = (try? context.fetch(FetchDescriptor<CategoryRule>())) ?? []
        for rule in rules where rule.pattern == key {
            context.delete(rule)
        }
        context.saveOrReport()
        SpendingHistory.shared.exclude(merchant: key)
    }
}
