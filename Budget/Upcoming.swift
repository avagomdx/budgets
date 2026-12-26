import Foundation
import SwiftData

// MARK: - Planned payments that repeat

enum RepeatRule: String, CaseIterable, Identifiable, Codable {
    case never = "", weekly, monthly, quarterly, yearly

    var id: String { rawValue }

    var title: String {
        switch self {
        case .never: return L("Never")
        case .weekly: return L("Every week")
        case .monthly: return L("Every month")
        case .quarterly: return L("Every 3 months")
        case .yearly: return L("Every year")
        }
    }

    /// The next date. `day`: the day of the month it started on, so the 31st stays the end of the month.
    func next(after date: Date, day: Int, calendar: Calendar = .current) -> Date? {
        let months: Int
        switch self {
        case .never: return nil
        case .weekly: return calendar.date(byAdding: .day, value: 7, to: date)
        case .monthly: months = 1
        case .quarterly: months = 3
        case .yearly: months = 12
        }
        guard let moved = calendar.date(byAdding: .month, value: months, to: date) else { return nil }
        let last = calendar.range(of: .day, in: .month, for: moved)?.count ?? 28
        var parts = calendar.dateComponents([.year, .month, .hour, .minute], from: moved)
        parts.day = min(max(day, 1), last)
        return calendar.date(from: parts)
    }
}

/// A repeating planned payment is a row of ordinary planned payments with the same `seriesKey`.
/// The next one is made ahead of time, so it's in the next period's plan too.
@MainActor
enum PlannedRepeat {
    /// Makes the coming ones, until just past the last period you have (and at least 5 weeks ahead).
    static func extend(context: ModelContext, now: Date = .now) {
        let all = (try? context.fetch(FetchDescriptor<PlannedPayment>(sortBy: [SortDescriptor(\.date)]))) ?? []
        let ends = ((try? context.fetch(FetchDescriptor<BudgetPeriod>())) ?? []).map(\.endDate)
        let horizon = max(ends.max() ?? now, Calendar.current.date(byAdding: .day, value: 35, to: now) ?? now)
        var added = false
        for (_, series) in Dictionary(grouping: all.filter { $0.repeats != .never }, by: \.seriesKey) {
            guard var last = series.max(by: { $0.date < $1.date }) else { continue }
            for _ in 0..<60 {
                guard let date = last.repeats.next(after: last.date, day: last.repeatDay), date < horizon else { break }
                let next = PlannedPayment(name: last.name, amount: last.money, date: date, note: last.note)
                next.payeeKey = last.payeeKey
                next.payeeName = last.payeeName
                next.paymentMethod = last.paymentMethod
                next.repeats = last.repeats
                next.repeatDay = last.repeatDay
                next.seriesKey = last.seriesKey
                context.insert(next)
                last = next
                added = true
            }
        }
        if added { context.saveOrReport() }
    }

    /// The later ones of the same series that aren't paid yet.
    static func later(than payment: PlannedPayment, context: ModelContext) -> [PlannedPayment] {
        guard !payment.seriesKey.isEmpty else { return [] }
        let all = (try? context.fetch(FetchDescriptor<PlannedPayment>())) ?? []
        return all.filter { $0.seriesKey == payment.seriesKey && $0.date > payment.date && !$0.isPaid }
    }

    /// Only this one doesn't happen. The last of a series moves to its next date, so the series goes on.
    static func skip(_ payment: PlannedPayment, context: ModelContext) {
        Notifications.cancelPlanned(key: payment.key)
        if later(than: payment, context: context).isEmpty,
           let next = payment.repeats.next(after: payment.date, day: payment.repeatDay) {
            payment.date = next
        } else {
            context.delete(payment)
        }
        context.saveOrReport()
        extend(context: context)
    }

    /// This one and all later ones go away; earlier ones stay as they were.
    static func stop(at payment: PlannedPayment, context: ModelContext) {
        let key = payment.seriesKey
        for item in later(than: payment, context: context) + [payment] {
            Notifications.cancelPlanned(key: item.key)
            context.delete(item)
        }
        for item in (try? context.fetch(FetchDescriptor<PlannedPayment>())) ?? [] where !key.isEmpty && item.seriesKey == key {
            item.repeats = .never
        }
        context.saveOrReport()
    }
}

// MARK: - Extra income you expect later

/// Money you expect in a period that isn't there yet, like holiday pay. Once that period is made,
/// it becomes ordinary extra income in it, with its date.
@Model
final class ExpectedIncome {
    var key: String = UUID().uuidString
    var name: String = ""
    private var amount: Double = 0
    var money: Decimal {
        get { Decimal(money: amount) }
        set { amount = newValue.double }
    }
    var date: Date = Date.now
    var repeatsYearly: Bool = false

    init(name: String, amount: Decimal, date: Date, repeatsYearly: Bool) {
        self.key = UUID().uuidString
        self.name = name
        self.amount = amount.double
        self.date = date
        self.repeatsYearly = repeatsYearly
    }
}

@MainActor
enum ExpectedIncomes {
    static let keyPrefix = "expected:"

    /// Puts what falls in a period you have into that period.
    static func place(context: ModelContext) {
        let items = (try? context.fetch(FetchDescriptor<ExpectedIncome>())) ?? []
        guard !items.isEmpty else { return }
        let periods = (try? context.fetch(FetchDescriptor<BudgetPeriod>())) ?? []
        var changed = false
        for item in items {
            guard let period = periods.first(where: { $0.contains(item.date) }) else { continue }
            let entry = IncomeEntry(name: item.name, amount: item.money, isExtra: true, date: item.date,
                                    sortOrder: 1000, sourceKey: keyPrefix + item.key)
            context.insert(entry)
            entry.period = period
            if item.repeatsYearly, let next = Calendar.current.date(byAdding: .year, value: 1, to: item.date) {
                item.date = next
            } else {
                context.delete(item)
            }
            changed = true
        }
        if changed { context.saveOrReport() }
    }
}

// MARK: - What happens when

/// Something that changes your money on a day: a fixed cost, a planned payment, extra income or payday.
struct MoneyEvent: Identifiable {
    enum Kind { case fixed, planned, income, payday }

    let id: String
    let date: Date
    let name: String
    /// Positive comes in, negative goes out.
    let amount: Decimal
    let kind: Kind
    var isPaid = false
    var note = ""

    var icon: String {
        switch kind {
        case .fixed: return "house.fill"
        case .planned: return "calendar"
        case .income: return "arrow.down"
        case .payday: return "banknote.fill"
        }
    }
}

@MainActor
enum Timeline {
    struct Day: Identifiable, Equatable {
        let date: Date
        /// What you have at the end of that day.
        let balance: Decimal
        var id: Date { date }
    }

    /// Everything that still changes your money before payday. Together exactly "Still going out".
    static func events(in period: BudgetPeriod, planned: [PlannedPayment], templates: [FixedCostTemplate],
                       hasBank: Bool, now: Date = .now) -> [MoneyEvent] {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now)
        let lastDay = calendar.startOfDay(for: period.lastDay)
        func inRange(_ date: Date) -> Date { min(max(calendar.startOfDay(for: date), today), max(lastDay, today)) }

        var events: [MoneyEvent] = []
        for cost in period.fixedCosts ?? [] {
            let left = FixedCostStatus.stillToPay(cost, templates: templates, hasBank: hasBank, now: now)
            guard left > 0 else { continue }
            let id = "fixed-\(cost.persistentModelID.hashValue)"
            let template = templates.first { $0.key == cost.templateKey }
            let days: [Date] = template.map { FixedCostStatus.chargeDays(of: $0, in: period) } ?? []
            let coming = days.filter { $0 >= today }
            if template?.frequency == .weekly, coming.count > 1 {
                // The rest of its amount over the weeks that are left; the last one takes the cents.
                let each = (left / Decimal(coming.count)).roundedToCents
                for (index, day) in coming.enumerated() {
                    let amount = index == coming.count - 1 ? left - each * Decimal(coming.count - 1) : each
                    events.append(MoneyEvent(id: id + "-\(index)", date: day, name: cost.name, amount: -amount, kind: .fixed))
                }
            } else {
                let isSpread = template?.mode == .spread && template?.frequency != .weekly && days.isEmpty
                let fallback: Date = isSpread ? period.lastDay : today
                let date: Date = coming.first ?? days.first ?? fallback
                let note: String = isSpread ? L("Set aside for later") : (template == nil ? L("No date known") : "")
                events.append(MoneyEvent(id: id, date: inRange(date), name: cost.name, amount: -left, kind: .fixed, note: note))
            }
        }
        for payment in planned where period.contains(payment.date) && !payment.isPaid {
            events.append(MoneyEvent(id: "planned-" + payment.key, date: inRange(payment.date), name: payment.name,
                                     amount: -payment.money, kind: .planned, note: payment.isOverdue ? L("Not seen yet") : ""))
        }
        for entry in period.incomes ?? [] where entry.isExtra && entry.date > now {
            events.append(MoneyEvent(id: "income-\(entry.persistentModelID.hashValue)", date: inRange(entry.date),
                                     name: entry.name, amount: entry.money, kind: .income))
        }
        return events.sorted { ($0.date, $0.amount) < ($1.date, $1.amount) }
    }

    /// Your money at the end of every day until payday. `perDay`: what you spend on an ordinary day.
    static func days(start: Decimal, events: [MoneyEvent], dailySpending total: Decimal, until lastDay: Date,
                     now: Date = .now) -> [Day] {
        let calendar = Calendar.current
        var day = calendar.startOfDay(for: now)
        let last = calendar.startOfDay(for: lastDay)
        let count = max((calendar.dateComponents([.day], from: day, to: last).day ?? 0) + 1, 1)
        var result: [Day] = []
        var balance = start
        for index in 1...count {
            balance += events.filter { calendar.isDate($0.date, inSameDayAs: day) }.reduce(Decimal(0)) { $0 + $1.amount }
            // From the total, so the last day comes out exactly.
            let spent = total * Decimal(index) / Decimal(count)
            result.append(Day(date: day, balance: (balance - spent).roundedToCents))
            day = calendar.date(byAdding: .day, value: 1, to: day) ?? day.addingTimeInterval(86_400)
        }
        return result
    }

    /// For the calendar: everything in [from, to), also in periods that don't exist yet.
    static func calendarEvents(from: Date, to: Date, periods: [BudgetPeriod], planned: [PlannedPayment],
                               templates: [FixedCostTemplate], expected: [ExpectedIncome], hasBank: Bool,
                               rule: PaydayRule = .saved) -> [MoneyEvent] {
        let calendar = Calendar.current
        var events: [MoneyEvent] = []
        for template in templates where template.money > 0 {
            for date in template.spec.chargeDates(from: from, to: to) {
                let period = periods.first(where: { $0.contains(date) })
                let cost = (period?.fixedCosts ?? []).first(where: { $0.templateKey == template.key })
                let isPaid = cost.map { FixedCostStatus.isPaid($0, templates: templates, hasBank: hasBank) } ?? false
                events.append(MoneyEvent(id: "fixed-\(template.key)-\(date.timeIntervalSince1970)", date: date,
                                         name: template.name, amount: -template.money, kind: .fixed, isPaid: isPaid))
            }
        }
        for payment in planned where payment.date >= from && payment.date < to {
            events.append(MoneyEvent(id: "planned-" + payment.key, date: calendar.startOfDay(for: payment.date),
                                     name: payment.name, amount: -payment.money, kind: .planned, isPaid: payment.isPaid))
        }
        // Repeating ones further away than they're made.
        for (_, series) in Dictionary(grouping: planned.filter { $0.repeats != .never }, by: \.seriesKey) {
            guard let last = series.max(by: { $0.date < $1.date }) else { continue }
            var date = last.date
            for _ in 0..<120 {
                guard let next = last.repeats.next(after: date, day: last.repeatDay), next < to else { break }
                date = next
                if date >= from {
                    events.append(MoneyEvent(id: "planned-\(last.seriesKey)-\(date.timeIntervalSince1970)",
                                             date: calendar.startOfDay(for: date), name: last.name,
                                             amount: -last.money, kind: .planned))
                }
            }
        }
        for entry in periods.flatMap({ $0.incomes ?? [] }) where entry.isExtra && entry.date >= from && entry.date < to {
            events.append(MoneyEvent(id: "income-\(entry.persistentModelID.hashValue)", date: calendar.startOfDay(for: entry.date),
                                     name: entry.name, amount: entry.money, kind: .income))
        }
        for item in expected where item.date >= from && item.date < to {
            events.append(MoneyEvent(id: "expected-" + item.key, date: calendar.startOfDay(for: item.date),
                                     name: item.name, amount: item.money, kind: .income))
        }
        // Paydays: from your periods, and after those from your pay day.
        var paydays = Set(periods.flatMap { [$0.startDate, $0.endDate] })
        if var next = paydays.max() {
            for _ in 0..<40 where next < to {
                next = rule.nextPayday(after: next)
                paydays.insert(next)
            }
        }
        func regularIncome(_ period: BudgetPeriod?) -> Decimal? {
            guard let period else { return nil }
            return (period.incomes ?? []).filter { !$0.isExtra }.reduce(Decimal(0)) { $0 + $1.money }
        }
        let salary: Decimal = regularIncome(periods.max { $0.startDate < $1.startDate }) ?? 0
        for payday in paydays where payday >= from && payday < to {
            let own = regularIncome(periods.first { calendar.isDate($0.startDate, inSameDayAs: payday) })
            events.append(MoneyEvent(id: "payday-\(payday.timeIntervalSince1970)", date: calendar.startOfDay(for: payday),
                                     name: L("Payday"), amount: own ?? salary, kind: .payday))
        }
        return events.sorted { $0.date == $1.date ? $0.amount > $1.amount : $0.date < $1.date }
    }
}

extension FixedCostStatus {
    /// The days in a period a fixed cost goes out. Empty for a cost you spread that isn't billed in it.
    static func chargeDays(of template: FixedCostTemplate, in period: BudgetPeriod) -> [Date] {
        if template.frequency == .monthly {
            return dueDate(of: template, in: period).map { [$0] } ?? []
        }
        return template.spec.chargeDates(from: period.startDate, to: period.endDate)
    }

    /// The first day it (still) goes out in its period: for showing it and putting costs in order.
    static func day(of cost: PeriodFixedCost, templates: [FixedCostTemplate], now: Date = .now) -> Date? {
        guard let period = cost.period, let template = templates.first(where: { $0.key == cost.templateKey }) else { return nil }
        let days = chargeDays(of: template, in: period)
        return days.first { $0 >= Calendar.current.startOfDay(for: now) } ?? days.last
    }
}

// MARK: - Enough on the right account?

/// With more than one account it can be enough together, but not on the account that a cost is taken from.
@MainActor
enum AccountCheck {
    struct Shortfall: Identifiable, Equatable {
        let account: String
        let short: Decimal
        /// The first payment there isn't enough for.
        let costName: String
        let date: Date
        var id: String { account }

        var text: String {
            L("\(account) is \(short.asCurrency) short for what's taken from it before payday. The first one it can't pay is \(costName), \(date.shortDayTitle).")
        }
    }

    static func shortfalls(period: BudgetPeriod, templates: [FixedCostTemplate], connections: [BankConnection],
                           balances: [String: Decimal], history: [HistoryPayment], now: Date = .now) -> [Shortfall] {
        let accounts = connections.filter(\.isValid).flatMap { $0.accounts ?? [] }.filter(\.isEnabled)
        let names = accounts.map(\.displayName)
        guard accounts.count > 1, Set(names).count == names.count else { return [] }
        // Which account a payee was last paid from.
        var accountOf: [String: String] = [:]
        for payment in history.sorted(by: { $0.date < $1.date }) where !payment.merchantKey.isEmpty {
            accountOf[payment.merchantKey] = payment.account
        }

        var costs: [String: [(name: String, date: Date, amount: Decimal)]] = [:]
        for cost in period.fixedCosts ?? [] {
            let left = FixedCostStatus.stillToPay(cost, templates: templates, hasBank: true, now: now)
            guard left > 0, let template = templates.first(where: { $0.key == cost.templateKey }),
                  let day = FixedCostStatus.day(of: cost, templates: templates, now: now),
                  let account = (template.bankKeyList + [MerchantKey.make(template.name)]).lazy.compactMap({ accountOf[$0] }).first
            else { continue }
            costs[account, default: []].append((cost.name, day, left))
        }
        return accounts.compactMap { account -> Shortfall? in
            guard let balance = balances[account.uid], let items = costs[account.displayName] else { return nil }
            let total = items.reduce(Decimal(0)) { $0 + $1.amount }
            guard total > balance else { return nil }
            var left = balance
            for item in items.sorted(by: { $0.date < $1.date }) {
                left -= item.amount
                if left < 0 {
                    return Shortfall(account: account.displayName, short: total - balance, costName: item.name, date: item.date)
                }
            }
            return nil
        }
    }

    private static let sentKey = "sentAccountShortfalls"

    /// Once per account and period, from five days before the payment it can't make.
    static func notify(context: ModelContext, now: Date = .now) {
        guard Notifications.isEnabled(.accountShort) else { return }
        let periods = (try? context.fetch(FetchDescriptor<BudgetPeriod>())) ?? []
        guard let period = periods.first(where: { $0.isCurrent }) else { return }
        let found = shortfalls(period: period, templates: (try? context.fetch(FetchDescriptor<FixedCostTemplate>())) ?? [],
                               connections: (try? context.fetch(FetchDescriptor<BankConnection>())) ?? [],
                               balances: Money.accountBalances, history: SpendingHistory.shared.payments, now: now)
        var sent = UserDefaults.standard.stringArray(forKey: sentKey) ?? []
        for item in found where item.date.timeIntervalSince(now) < 5 * 86_400 {
            let id = "\(item.account)|\(Int(period.startDate.timeIntervalSince1970))"
            guard !sent.contains(id) else { continue }
            sent.append(id)
            Notifications.send(id: "account-short-" + item.account, title: L("Move money to \(item.account)"), body: item.text)
        }
        UserDefaults.standard.set(Array(sent.suffix(40)), forKey: sentKey)
    }
}

// MARK: - Loans

/// What's left of a loan you pay off with a fixed cost, and when it's done.
struct LoanState: Equatable {
    let left: Decimal
    /// Nil when the payment doesn't even cover the interest.
    let end: Date?

    static func make(owed: Decimal, on date: Date, yearlyRate: Decimal, spec: FixedCostSpec, now: Date = .now) -> LoanState? {
        guard owed > 0, spec.amount > 0 else { return nil }
        let calendar = Calendar.current
        let perYear: Decimal
        switch spec.frequency {
        case .weekly: perYear = 52
        case .monthly: perYear = 12
        case .quarterly: perYear = 4
        case .yearly: perYear = 1
        }
        let rate = yearlyRate / 100 / perYear
        guard owed * rate < spec.amount else { return LoanState(left: owed, end: nil) }
        // The payment of the day you filled it in was already off it.
        let from = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: date)) ?? date
        let to = calendar.date(byAdding: .year, value: 60, to: date) ?? date
        var balance = owed
        var today = owed
        for day in spec.chargeDates(from: from, to: to) {
            balance = (balance + balance * rate - spec.amount).roundedToCents
            if day <= now { today = max(balance, 0) }
            if balance <= 0 { return LoanState(left: today, end: day) }
        }
        return LoanState(left: today, end: nil)
    }

    var text: String {
        if left <= 0 { return L("Paid off") }
        let amount = left.asCurrency + L(" to go")
        guard let end else { return amount + L(", the payment doesn't cover the interest") }
        return amount + L(", paid off in ") + end.formatted(.dateTime.month(.wide).year())
    }
}

extension FixedCostTemplate {
    var isLoan: Bool { loanDate != nil && loanMoney > 0 }

    var loan: LoanState? {
        guard let loanDate else { return nil }
        return LoanState.make(owed: loanMoney, on: loanDate, yearlyRate: loanRate, spec: spec)
    }
}
