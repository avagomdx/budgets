import Foundation
import SwiftData

/// Creates pay periods and computes period totals.
@MainActor
enum PeriodManager {
    static let leftoverSourceKey = "leftover-from-previous-period"

    // MARK: - Creating periods

    /// Makes sure a period exists for today. Missed periods are created as well;
    /// only the newest one still needs a check-in.
    static func ensureCurrentPeriod(context: ModelContext, rule: PaydayRule = .saved) {
        removeOldLeftoverIncome(context: context)
        fillMissingBudgets(context: context)
        let now = Date.now
        let descriptor = FetchDescriptor<BudgetPeriod>(sortBy: [SortDescriptor(\.startDate)])
        let periods = (try? context.fetch(descriptor)) ?? []

        guard var latest = periods.last else {
            let start = rule.periodStart(containing: now)
            _ = createPeriod(start: start, end: rule.nextPayday(after: start), checkedIn: false, context: context)
            context.saveOrReport()
            return
        }

        var created = 0
        while latest.endDate <= now && created < 36 {
            let start = latest.endDate
            let end = rule.nextPayday(after: start)
            latest = createPeriod(start: start, end: end, checkedIn: end <= now, context: context)
            created += 1
        }
        if created > 0 {
            context.saveOrReport()
        }
    }

    /// Left-over money used to be added by hand as income at the check-in. It now moves to the
    /// next period automatically, so those entries would count it twice. Removed once.
    private static func removeOldLeftoverIncome(context: ModelContext) {
        let doneKey = "removedOldLeftoverIncome"
        guard !UserDefaults.standard.bool(forKey: doneKey) else { return }
        let key = leftoverSourceKey
        let descriptor = FetchDescriptor<IncomeEntry>(predicate: #Predicate<IncomeEntry> { $0.sourceKey == key })
        for entry in (try? context.fetch(descriptor)) ?? [] {
            context.delete(entry)
        }
        context.saveOrReport()
        UserDefaults.standard.set(true, forKey: doneKey)
    }

    /// Periods from before budgets were kept per period (or from an old backup) get the
    /// categories' starting budgets.
    private static func fillMissingBudgets(context: ModelContext) {
        let periods = (try? context.fetch(FetchDescriptor<BudgetPeriod>())) ?? []
        let empty = periods.filter { ($0.budgets ?? []).isEmpty }
        guard !empty.isEmpty else { return }
        let categories = (try? context.fetch(FetchDescriptor<BudgetCategory>())) ?? []
        for period in empty {
            for category in categories where category.startingBudget > 0 {
                let item = PeriodBudget(amount: category.startingBudget)
                context.insert(item)
                item.period = period
                item.category = category
            }
        }
        context.saveOrReport()
    }

    /// Sets a category's usual budget in one period (what was moved or left over stays on top).
    static func setBudget(_ amount: Decimal, for category: BudgetCategory, in period: BudgetPeriod,
                          context: ModelContext) {
        let id = category.persistentModelID
        if let existing = (period.budgets ?? []).first(where: { $0.category?.persistentModelID == id }) {
            existing.money = amount
        } else {
            let item = PeriodBudget(amount: amount)
            context.insert(item)
            item.period = period
            item.category = category
        }
        context.saveOrReport()
    }

    /// Gives `period` the budgets of `source`; without a source, the categories' starting budgets.
    static func copyBudgets(into period: BudgetPeriod, from source: BudgetPeriod?, context: ModelContext) {
        let categories = (try? context.fetch(FetchDescriptor<BudgetCategory>())) ?? []
        for category in categories {
            let amount = source.map { $0.baseBudget(for: category) } ?? category.startingBudget
            let id = category.persistentModelID
            if let existing = (period.budgets ?? []).first(where: { $0.category?.persistentModelID == id }) {
                existing.money = amount
            } else if amount > 0 {
                let item = PeriodBudget(amount: amount)
                context.insert(item)
                item.period = period
                item.category = category
            }
        }
    }

    /// Creates a period and fills it with copies of the default income and fixed costs.
    @discardableResult
    static func createPeriod(start: Date, end: Date, checkedIn: Bool, context: ModelContext) -> BudgetPeriod {
        let existing = (try? context.fetch(FetchDescriptor<BudgetPeriod>(sortBy: [SortDescriptor(\.startDate)]))) ?? []
        let previous = existing.last { $0.startDate < start }
        let period = BudgetPeriod(startDate: start, endDate: end, isCheckedIn: checkedIn)
        context.insert(period)
        // Budgets are copied from the period before.
        copyBudgets(into: period, from: previous, context: context)

        let sources = (try? context.fetch(FetchDescriptor<IncomeSource>(sortBy: [SortDescriptor(\.sortOrder)]))) ?? []
        for (index, source) in sources.enumerated() {
            let entry = IncomeEntry(name: source.name, amount: source.money, isExtra: false,
                                    date: start, sortOrder: index, sourceKey: source.key)
            context.insert(entry)
            entry.period = period
        }

        let templates = (try? context.fetch(FetchDescriptor<FixedCostTemplate>(sortBy: [SortDescriptor(\.sortOrder)]))) ?? []
        var order = 0
        for template in templates {
            let charge = template.spec.charge(start: start, end: end)
            guard charge.amount > 0 else { continue }
            let cost = PeriodFixedCost(name: template.name, amount: charge.amount, isSavings: template.isSavings,
                                       sortOrder: order, templateKey: template.key, detail: charge.detail)
            context.insert(cost)
            cost.period = period
            cost.category = template.category
            order += 1
        }
        // Extra income you expected in it (like holiday pay).
        ExpectedIncomes.place(context: context)
        return period
    }

    /// Adds default fixed costs that aren't in the period yet (matched by their default).
    /// Costs already in the period are left as they are. Returns how many were added.
    @discardableResult
    static func addMissingDefaultFixedCosts(to period: BudgetPeriod, context: ModelContext) -> Int {
        let existingKeys = Set((period.fixedCosts ?? []).map(\.templateKey).filter { !$0.isEmpty })
        let templates = (try? context.fetch(FetchDescriptor<FixedCostTemplate>(sortBy: [SortDescriptor(\.sortOrder)]))) ?? []
        var order = ((period.fixedCosts ?? []).map(\.sortOrder).max() ?? -1) + 1
        var added = 0
        for template in templates where !existingKeys.contains(template.key) {
            let charge = template.spec.charge(start: period.startDate, end: period.endDate)
            guard charge.amount > 0 else { continue }
            let cost = PeriodFixedCost(name: template.name, amount: charge.amount, isSavings: template.isSavings,
                                       sortOrder: order, templateKey: template.key, detail: charge.detail)
            context.insert(cost)
            cost.period = period
            cost.category = template.category
            order += 1
            added += 1
        }
        context.saveOrReport()
        return added
    }

    /// Creates the period after `period` ahead of time, so you can plan its income and see
    /// what's left for it. Returns the next period if it already exists.
    @discardableResult
    static func planNextPeriod(after period: BudgetPeriod, context: ModelContext,
                               rule: PaydayRule = .saved) -> BudgetPeriod {
        let periods = (try? context.fetch(FetchDescriptor<BudgetPeriod>(sortBy: [SortDescriptor(\.startDate)]))) ?? []
        if let next = periods.first(where: { $0.startDate >= period.endDate }) {
            return next
        }
        let next = createPeriod(start: period.endDate, end: rule.nextPayday(after: period.endDate),
                                checkedIn: false, context: context)
        context.saveOrReport()
        PlannedRepeat.extend(context: context)
        return next
    }

    /// Removes a period that hasn't started yet (with its planned income and fixed costs).
    static func removePlannedPeriod(_ period: BudgetPeriod, context: ModelContext) {
        guard period.startDate > .now else { return }
        context.delete(period)
        context.saveOrReport()
    }

    /// Salary came early: end the current period today and start the next one.
    /// If you already planned the next period, that one starts today instead.
    static func startNextPeriodEarly(current: BudgetPeriod, context: ModelContext, rule: PaydayRule = .saved) {
        let today = Calendar.current.startOfDay(for: .now)
        guard today > current.startDate else { return }
        let scheduledPayday = current.endDate
        current.endDate = today

        let periods = (try? context.fetch(FetchDescriptor<BudgetPeriod>(sortBy: [SortDescriptor(\.startDate)]))) ?? []
        if let planned = periods.first(where: { $0.startDate >= scheduledPayday }) {
            let oldStart = planned.startDate
            planned.startDate = today
            for entry in planned.incomes ?? [] where !entry.isExtra && entry.date == oldStart {
                entry.date = today
            }
        } else {
            let end = rule.nextPayday(after: max(scheduledPayday, today))
            createPeriod(start: today, end: end, checkedIn: false, context: context)
        }
        context.saveOrReport()
    }

    /// After the payday rule changes: move the end of the current period to the new next payday,
    /// and move any periods you planned ahead along with it.
    static func applyRuleToCurrentPeriod(context: ModelContext, rule: PaydayRule) {
        let descriptor = FetchDescriptor<BudgetPeriod>(sortBy: [SortDescriptor(\.startDate)])
        let periods = (try? context.fetch(descriptor)) ?? []
        guard let current = periods.last(where: { $0.isCurrent }) ?? periods.last else { return }
        current.endDate = rule.nextPayday(after: current.startDate)
        var previousEnd = current.endDate
        for planned in periods where planned.startDate > current.startDate {
            let oldStart = planned.startDate
            planned.startDate = previousEnd
            planned.endDate = rule.nextPayday(after: previousEnd)
            for entry in planned.incomes ?? [] where !entry.isExtra && entry.date == oldStart {
                entry.date = previousEnd
            }
            previousEnd = planned.endDate
        }
        context.saveOrReport()
        ensureCurrentPeriod(context: context, rule: rule)
    }

    /// Deletes all budget data so the setup wizard can run again. Bank connections are kept.
    static func resetAllData(context: ModelContext) {
        BalanceGaps.shared.reset()
        for item in (try? context.fetch(FetchDescriptor<Expense>())) ?? [] { context.delete(item) }
        for item in (try? context.fetch(FetchDescriptor<IncomeEntry>())) ?? [] { context.delete(item) }
        for item in (try? context.fetch(FetchDescriptor<PeriodFixedCost>())) ?? [] { context.delete(item) }
        for item in (try? context.fetch(FetchDescriptor<PeriodBudget>())) ?? [] { context.delete(item) }
        for item in (try? context.fetch(FetchDescriptor<BudgetPeriod>())) ?? [] { context.delete(item) }
        for item in (try? context.fetch(FetchDescriptor<CategoryRule>())) ?? [] { context.delete(item) }
        for item in (try? context.fetch(FetchDescriptor<SavingsGoal>())) ?? [] { context.delete(item) }
        for item in (try? context.fetch(FetchDescriptor<PlannedPayment>())) ?? [] { context.delete(item) }
        for item in (try? context.fetch(FetchDescriptor<CashWithdrawal>())) ?? [] { context.delete(item) }
        for item in (try? context.fetch(FetchDescriptor<BudgetCategory>())) ?? [] { context.delete(item) }
        for item in (try? context.fetch(FetchDescriptor<IncomeSource>())) ?? [] { context.delete(item) }
        for item in (try? context.fetch(FetchDescriptor<FixedCostTemplate>())) ?? [] { context.delete(item) }
        for item in (try? context.fetch(FetchDescriptor<IncomingPayment>())) ?? [] { context.delete(item) }
        for item in (try? context.fetch(FetchDescriptor<ExpensePart>())) ?? [] { context.delete(item) }
        for item in (try? context.fetch(FetchDescriptor<ExpectedIncome>())) ?? [] { context.delete(item) }
        for item in (try? context.fetch(FetchDescriptor<TripBudget>())) ?? [] { context.delete(item) }
        context.saveOrReport()
        SpendingHistory.shared.clear()
    }

    // MARK: - Looking up periods

    /// The selected period, or the current one, or the newest one.
    static func resolve(_ id: PersistentIdentifier?, in periods: [BudgetPeriod]) -> BudgetPeriod? {
        if let id, let match = periods.first(where: { $0.persistentModelID == id }) {
            return match
        }
        return periods.last(where: { $0.isCurrent }) ?? periods.last
    }

    static func previous(of period: BudgetPeriod, in periods: [BudgetPeriod]) -> BudgetPeriod? {
        periods.last { $0.startDate < period.startDate }
    }

    // MARK: - Totals

    static func expenses(in period: BudgetPeriod, from expenses: [Expense]) -> [Expense] {
        expenses.filter { period.contains($0.date) }
    }

    static func spent(in period: BudgetPeriod, expenses: [Expense]) -> Decimal {
        expenses.reduce(0) { total, expense in
            period.contains(expense.date) ? total + expense.netMoney : total
        }
    }

    /// Everything that counts for a category. A payment can count for more than one, so these can
    /// add up to more than you spent; use `spent(in:expenses:)` for the total.
    static func spent(in period: BudgetPeriod, category: BudgetCategory, expenses: [Expense]) -> Decimal {
        expenses.reduce(0) { total, expense in
            guard period.contains(expense.date), let share = expense.counted(in: category) else { return total }
            return total + share
        }
    }

    /// What you spent without a category.
    static func spentWithoutCategory(in period: BudgetPeriod, expenses: [Expense]) -> Decimal {
        expenses.reduce(0) { total, expense in
            guard period.contains(expense.date) else { return total }
            return total + expense.shares.reduce(Decimal(0)) { $1.category == nil ? $0 + $1.amount : $0 }
        }
    }

    /// What's still in your budgets, for looking ahead: money that will probably go out. A payment
    /// that counts for two categories uses up one budget here (the one of its own category, or if
    /// that has none, the first other one). It went out once, so it can't free up money twice.
    static func restOfBudgets(in period: BudgetPeriod, categories: [BudgetCategory], expenses: [Expense]) -> Decimal {
        var budgets: [PersistentIdentifier: Decimal] = [:]
        for category in categories {
            let budget = period.budget(for: category)
            if budget > 0 { budgets[category.persistentModelID] = budget }
        }
        var used: [PersistentIdentifier: Decimal] = [:]
        for expense in expenses where period.contains(expense.date) {
            for share in expense.shares {
                let own = share.category?.persistentModelID
                if let own, budgets[own] != nil {
                    used[own, default: 0] += share.amount
                } else if let other = expense.alsoCounted.first(where: { budgets[$0.persistentModelID] != nil }) {
                    used[other.persistentModelID, default: 0] += share.amount
                }
            }
        }
        return budgets.reduce(0) { $0 + max(0, $1.value - (used[$1.key] ?? 0)) }
    }

    /// What was left at the end of all earlier periods (negative when you overspent).
    /// It moves to the next period automatically.
    static func carriedOver(into period: BudgetPeriod, expenses: [Expense]) -> Decimal {
        guard let context = period.modelContext else { return 0 }
        let periods = (try? context.fetch(FetchDescriptor<BudgetPeriod>(sortBy: [SortDescriptor(\.startDate)]))) ?? []
        let earlier = periods.filter { $0.startDate < period.startDate }
        guard !earlier.isEmpty else { return 0 }
        let totals = PeriodTotals(periods: earlier, expenses: expenses, context: context)
        var carry: Decimal = 0
        for (index, item) in earlier.enumerated() {
            carry += item.totalIncome - item.totalFixedCosts - totals.planned[index] - totals.spent[index]
        }
        return carry
    }

    /// Like `carriedOver`, but for periods that haven't ended yet it assumes you'll still use
    /// your budgets: per category, the budget or what you spent, whichever is higher.
    /// Only differs from `carriedOver` for a period planned ahead.
    static func expectedCarryOver(into period: BudgetPeriod, expenses: [Expense]) -> Decimal {
        guard let context = period.modelContext else { return 0 }
        let periods = (try? context.fetch(FetchDescriptor<BudgetPeriod>(sortBy: [SortDescriptor(\.startDate)]))) ?? []
        let categories = (try? context.fetch(FetchDescriptor<BudgetCategory>())) ?? []
        let earlierPeriods = periods.filter { $0.startDate < period.startDate }
        guard !earlierPeriods.isEmpty else { return 0 }
        let totals = PeriodTotals(periods: earlierPeriods, expenses: expenses, context: context)
        var carry: Decimal = 0
        for (index, earlier) in earlierPeriods.enumerated() {
            var expectedSpent = totals.spent[index]
            if earlier.endDate > .now {
                expectedSpent += restOfBudgets(in: earlier, categories: categories, expenses: expenses)
            }
            carry += earlier.totalIncome - earlier.totalFixedCosts - totals.planned[index] - expectedSpent
        }
        return carry
    }

    /// Spent and planned per period, in one pass over the expenses and one fetch of the planned
    /// payments (instead of once per period). `periods` must be sorted by start date.
    struct PeriodTotals {
        var spent: [Decimal]
        var planned: [Decimal]

        init(periods: [BudgetPeriod], expenses: [Expense], context: ModelContext) {
            spent = Array(repeating: 0, count: periods.count)
            planned = Array(repeating: 0, count: periods.count)
            for expense in expenses {
                if let index = Self.index(of: expense.date, in: periods) {
                    spent[index] += expense.netMoney
                }
            }
            let payments = (try? context.fetch(FetchDescriptor<PlannedPayment>())) ?? []
            for payment in payments {
                if let index = Self.index(of: payment.date, in: periods) {
                    planned[index] += payment.money
                }
            }
        }

        /// The period containing `date` (binary search on the start dates).
        static func index(of date: Date, in periods: [BudgetPeriod]) -> Int? {
            var low = 0
            var high = periods.count - 1
            var found: Int?
            while low <= high {
                let mid = (low + high) / 2
                if periods[mid].startDate <= date {
                    found = mid
                    low = mid + 1
                } else {
                    high = mid - 1
                }
            }
            guard let found, periods[found].contains(date) else { return nil }
            return found
        }
    }

    /// From last period + income − fixed costs − planned payments − spent.
    static func leftToSpend(in period: BudgetPeriod, expenses: [Expense]) -> Decimal {
        carriedOver(into: period, expenses: expenses) + period.availableToSpend - spent(in: period, expenses: expenses)
    }

    /// Budget for a category in a period. (What's left over moves on as a whole, not per category.)
    static func effectiveBudget(category: BudgetCategory, period: BudgetPeriod,
                                periods: [BudgetPeriod], expenses: [Expense]) -> Decimal {
        period.budget(for: category)
    }

    /// Fixed costs (incl. savings) in a period assigned to a category.
    static func fixedCosts(in period: BudgetPeriod, category: BudgetCategory) -> Decimal {
        let id = category.persistentModelID
        return (period.fixedCosts ?? []).reduce(0) { total, cost in
            cost.category?.persistentModelID == id ? total + cost.money : total
        }
    }

    // MARK: - Changing a fixed cost "from now on"

    /// After changing a default fixed cost: every period from `period` on gets it again as the
    /// default says (amount worked out per period). A period in which it isn't charged loses it.
    /// What the bank already paid stays with the period.
    static func applyFromNowOn(_ template: FixedCostTemplate, startingAt period: BudgetPeriod, context: ModelContext) {
        let periods = (try? context.fetch(FetchDescriptor<BudgetPeriod>(sortBy: [SortDescriptor(\.startDate)]))) ?? []
        for item in periods where item.startDate >= period.startDate {
            let copies = (item.fixedCosts ?? []).filter { $0.templateKey == template.key }
            let charge = template.spec.charge(start: item.startDate, end: item.endDate)
            if charge.amount > 0 {
                if let copy = copies.first {
                    copy.name = template.name
                    copy.money = charge.amount
                    copy.detail = charge.detail
                    copy.isSavings = template.isSavings
                } else {
                    let order = ((item.fixedCosts ?? []).map(\.sortOrder).max() ?? -1) + 1
                    let copy = PeriodFixedCost(name: template.name, amount: charge.amount, isSavings: template.isSavings,
                                               sortOrder: order, templateKey: template.key, detail: charge.detail)
                    context.insert(copy)
                    copy.period = item
                }
            } else {
                copies.forEach { context.delete($0) }
            }
        }
        syncCategory(of: template, context: context)
        FixedCostMatcher.requestLearning()
        context.saveOrReport()
    }

    /// Stops a fixed cost from `period` on: the default goes, and so do its copies from then on.
    /// Earlier periods keep theirs.
    static func removeFromNowOn(_ template: FixedCostTemplate, startingAt period: BudgetPeriod, context: ModelContext) {
        let periods = (try? context.fetch(FetchDescriptor<BudgetPeriod>())) ?? []
        for item in periods where item.startDate >= period.startDate {
            for copy in item.fixedCosts ?? [] where copy.templateKey == template.key {
                context.delete(copy)
            }
        }
        context.delete(template)
        context.saveOrReport()
    }

    /// Gives every period copy of a default fixed cost the same category as the default.
    static func syncCategory(of template: FixedCostTemplate, context: ModelContext) {
        let key = template.key
        let descriptor = FetchDescriptor<PeriodFixedCost>(predicate: #Predicate<PeriodFixedCost> { $0.templateKey == key })
        for cost in (try? context.fetch(descriptor)) ?? [] {
            cost.category = template.category
        }
        context.saveOrReport()
    }

    /// Number of days left in the period, including today.
    static func daysLeft(in period: BudgetPeriod) -> Int {
        let today = Calendar.current.startOfDay(for: .now)
        let days = Calendar.current.dateComponents([.day], from: today, to: period.endDate).day ?? 0
        return max(days, 1)
    }
}
