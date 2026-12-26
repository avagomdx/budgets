import SwiftUI
import SwiftData

// MARK: - Money you have now

/// Your real money: bank balances (fetched on every sync and remembered) plus cash.
@MainActor
enum Money {
    static let bankUpdatedKey = "bankBalanceUpdated"
    private static let balancesKey = "bankBalancesByAccount"
    /// The accounts that gave their balance the last time it was asked.
    private(set) static var refreshed: Set<String> = []
    private static let manualKey = "bankBalanceManual"
    private static let excludedKey = "moneyExcludedAccounts"

    /// Last known balance per bank account (account ID → amount).
    static var accountBalances: [String: Decimal] {
        guard let data = UserDefaults.standard.data(forKey: balancesKey),
              let decoded = try? JSONDecoder().decode([String: Double].self, from: data) else { return [:] }
        return decoded.mapValues { Decimal(money: $0) }
    }

    /// Accounts you don't want counted, like a savings account.
    static var excludedAccounts: Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: excludedKey) ?? [])
    }

    static func setExcluded(_ uid: String, _ excluded: Bool) {
        var set = excludedAccounts
        if excluded {
            set.insert(uid)
        } else {
            set.remove(uid)
        }
        UserDefaults.standard.set(Array(set), forKey: excludedKey)
        touch()
    }

    static var bankUpdated: Date? {
        let value = UserDefaults.standard.double(forKey: bankUpdatedKey)
        return value > 0 ? Date(timeIntervalSince1970: value) : nil
    }

    /// Amount you typed in yourself, used when no bank is connected.
    static var manualBank: Decimal? {
        (UserDefaults.standard.object(forKey: manualKey) as? Double).map { Decimal(money: $0) }
    }

    static func setManualBank(_ amount: Decimal?) {
        if let amount {
            UserDefaults.standard.set(amount.double, forKey: manualKey)
        } else {
            UserDefaults.standard.removeObject(forKey: manualKey)
        }
        touch()
    }

    /// The accounts of your current bank connections (the ones listed under "Money now").
    static func currentAccountIDs(_ connections: [BankConnection]) -> Set<String> {
        Set(connections.filter(\.isValid).flatMap { $0.accounts ?? [] }.filter(\.isEnabled).map(\.uid))
    }

    /// Bank money: the connected accounts you count, or the amount you typed in.
    /// Only accounts of your current connections count: a balance remembered from an older or
    /// expired connection (e.g. after reconnecting a bank) is left out.
    static func bankTotal(connections: [BankConnection]) -> Decimal? {
        guard connections.contains(where: \.isValid) else { return manualBank }
        return total(balances: accountBalances, counted: currentAccountIDs(connections), excluded: excludedAccounts)
    }

    /// Sum of the balances of the counted accounts. Nil when none of them has a balance yet.
    nonisolated static func total(balances: [String: Decimal], counted: Set<String>, excluded: Set<String>) -> Decimal? {
        let known = balances.filter { counted.contains($0.key) && !excluded.contains($0.key) }
        let anyKnown = balances.keys.contains { counted.contains($0) }
        guard anyKnown else { return nil }
        return known.values.reduce(0, +)
    }

    /// Whether Budget knows any of your real money yet.
    static func isKnown(connections: [BankConnection]) -> Bool {
        bankTotal(connections: connections) != nil || CashWallet.countedAt != nil
    }

    /// Fetches the balance of every connected account and remembers it.
    @discardableResult
    static func refreshBankBalance(context: ModelContext) async -> Bool {
        let connections = ((try? context.fetch(FetchDescriptor<BankConnection>())) ?? []).filter(\.isValid)
        guard !connections.isEmpty, let client = try? EnableBankingClient.fromSettings() else { return false }
        var balances = accountBalances
        refreshed = []
        var found = false
        let home = ExchangeRates.home(context: context)
        for connection in connections {
            for account in connection.accounts ?? [] where account.isEnabled {
                if let money = try? await client.balance(accountUID: account.uid, booked: true) {
                    var amount = money.amount
                    if let currency = money.currency?.uppercased(), currency != home, currency.count == 3 {
                        let table = await ExchangeRates.load([currency], to: home, from: .now)
                        amount = ExchangeRates.convert(amount, from: currency, to: home, on: .now, in: table) ?? amount
                    }
                    balances[account.uid] = amount
                    refreshed.insert(account.uid)
                    found = true
                }
            }
        }
        guard found else { return false }
        // Forget balances of accounts that are no longer connected.
        let current = currentAccountIDs(connections)
        balances = balances.filter { current.contains($0.key) }
        if let data = try? JSONEncoder().encode(balances.mapValues(\.double)) {
            UserDefaults.standard.set(data, forKey: balancesKey)
        }
        touch()
        return true
    }

    /// Lets screens that read `bankUpdatedKey` with @AppStorage update.
    private static func touch() {
        UserDefaults.standard.set(Date.now.timeIntervalSince1970, forKey: bankUpdatedKey)
        HomeAssistant.dataChanged()
        AutoBackup.dataChanged()
    }
}

// MARK: - What still has to go out

@MainActor
enum FixedCostStatus {
    /// How much of a fixed cost still has to go out in its period.
    /// Paid as far as the bank shows it, or ticked off by you; otherwise estimated from its usual date.
    static func stillToPay(_ cost: PeriodFixedCost, templates: [FixedCostTemplate], hasBank: Bool,
                           now: Date = .now) -> Decimal {
        if cost.markedPaid { return 0 }
        if cost.paidMoney > 0 || cost.markedUnpaid { return max(0, cost.money - cost.paidMoney) }
        guard let period = cost.period else { return cost.money }
        if period.startDate > now { return cost.money }
        if period.endDate <= now { return 0 }
        guard let template = templates.first(where: { $0.key == cost.templateKey }) else { return cost.money }
        // Recognised at the bank, but not paid yet.
        if hasBank && !template.bankKeyList.isEmpty { return cost.money }
        // Set aside for later: that money has to stay.
        if template.mode == .spread {
            // Its bill came earlier this period: that's what it was put aside for.
            let due = template.spec.chargeDates(from: period.startDate, to: period.endDate).first
            return due.map { $0 < Calendar.current.startOfDay(for: now) } == true ? 0 : cost.money
        }
        if template.frequency == .weekly {
            let total = period.endDate.timeIntervalSince(period.startDate)
            let left = period.endDate.timeIntervalSince(now)
            return total > 0 ? (cost.money * Decimal(max(0, min(1, left / total)))).roundedToCents : cost.money
        }
        guard let due = dueDate(of: template, in: period) else { return cost.money }
        return due < Calendar.current.startOfDay(for: now) ? 0 : cost.money
    }

    /// The day in the period with the same day of the month as the fixed cost's usual date.
    static func dueDate(of template: FixedCostTemplate, in period: BudgetPeriod) -> Date? {
        let calendar = Calendar.current
        let wantedDay = calendar.component(.day, from: template.anchorDate)
        var day = calendar.startOfDay(for: period.startDate)
        while day < period.endDate {
            let lastDayOfMonth = calendar.range(of: .day, in: .month, for: day)?.count ?? 31
            if calendar.component(.day, from: day) == min(wantedDay, lastDayOfMonth) {
                return day
            }
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
            day = next
        }
        return nil
    }

    static func isPaid(_ cost: PeriodFixedCost, templates: [FixedCostTemplate], hasBank: Bool) -> Bool {
        stillToPay(cost, templates: templates, hasBank: hasBank) <= 0
    }

    static func progress(_ costs: [PeriodFixedCost], templates: [FixedCostTemplate], hasBank: Bool,
                         now: Date = .now) -> PaymentProgress {
        PaymentProgress(
            total: costs.reduce(0) { $0 + $1.money },
            left: costs.reduce(0) { $0 + stillToPay($1, templates: templates, hasBank: hasBank, now: now) }
        )
    }
}

/// How far a group of payments is: everything together, what's paid, and what still has to go out.
struct PaymentProgress: Equatable {
    let total: Decimal
    let left: Decimal
    /// Always adds up with what's left to the total.
    var paid: Decimal { total - left }

    init(total: Decimal, left: Decimal) {
        self.total = total
        self.left = left
    }

    init(planned: [PlannedPayment]) {
        total = planned.reduce(0) { $0 + $1.money }
        left = planned.filter { !$0.isPaid }.reduce(0) { $0 + $1.money }
    }
}

// MARK: - The numbers

/// Everything needed for "Can I make it?" for the current period and the next one.
struct SurvivalNumbers {
    let bank: Decimal?
    let cash: Decimal
    let fixedStillToPay: Decimal
    let plannedStillToPay: Decimal
    let incomeStillToCome: Decimal
    /// What's left of this period's budgets (per category: budget minus spent, at least 0).
    let restOfBudgets: Decimal

    let next: BudgetPeriod?
    let nextIncome: Decimal
    let nextFixed: Decimal
    let nextPlanned: Decimal
    /// Spending in the next period if you use your budgets (or what you already spent, if more).
    let nextBudgets: Decimal
    /// Already spent in the next period (normally nothing).
    let nextSpent: Decimal

    /// On your accounts but with a purpose: spread costs and savings goals (see `SetAside`).
    var setAside: Decimal = 0
    /// What you spent per day so far this period. Nil in its first days, when it says nothing yet.
    var spentPerDay: Decimal?

    var moneyNow: Decimal { (bank ?? 0) + cash }

    var stillGoingOut: Decimal { fixedStillToPay + plannedStillToPay - incomeStillToCome }

    func leftAtPayday(useBudgets: Bool) -> Decimal {
        moneyNow - stillGoingOut - setAside - (useBudgets ? restOfBudgets : 0)
    }

    /// What you'd have left at payday if you go on spending like you did so far.
    /// `days`: until payday, today included (today's spending is mostly done).
    func leftAtPace(days: Int) -> Decimal? {
        spentPerDay.map { leftAtPayday(useBudgets: false) - $0 * Decimal(max(days - 1, 0)) }
    }

    func paceText(days: Int) -> String? {
        guard let spentPerDay, spentPerDay > 0, let left = leftAtPace(days: days) else { return nil }
        let pace = L("At your pace so far, \(spentPerDay.asCurrency) a day, ")
        return pace + (left >= 0 ? L("you'd have about \(left.roundedToCents.asCurrency) left.")
                                 : L("you'd be about \((-left).roundedToCents.asCurrency) short."))
    }

    /// This period, the next one and their numbers, for screens and messages outside Home.
    @MainActor
    static func load(context: ModelContext) -> (current: BudgetPeriod, next: BudgetPeriod?, numbers: SurvivalNumbers)? {
        let periods = (try? context.fetch(FetchDescriptor<BudgetPeriod>(sortBy: [SortDescriptor(\.startDate)]))) ?? []
        guard let current = periods.last(where: { $0.isCurrent }) else { return nil }
        let next = periods.first { $0.startDate >= current.endDate }
        let numbers = make(current: current, next: next,
                           expenses: (try? context.fetch(FetchDescriptor<Expense>())) ?? [],
                           planned: (try? context.fetch(FetchDescriptor<PlannedPayment>())) ?? [],
                           templates: (try? context.fetch(FetchDescriptor<FixedCostTemplate>())) ?? [],
                           categories: (try? context.fetch(FetchDescriptor<BudgetCategory>())) ?? [],
                           withdrawals: (try? context.fetch(FetchDescriptor<CashWithdrawal>())) ?? [],
                           connections: (try? context.fetch(FetchDescriptor<BankConnection>())) ?? [],
                           periods: periods, goals: (try? context.fetch(FetchDescriptor<SavingsGoal>())) ?? [],
                           trips: (try? context.fetch(FetchDescriptor<TripBudget>())) ?? [])
        return (current, next, numbers)
    }

    /// One or two sentences with the numbers of Home, for Siri and the weekly summary.
    @MainActor
    static func summary(context: ModelContext) -> String? {
        let periods = (try? context.fetch(FetchDescriptor<BudgetPeriod>(sortBy: [SortDescriptor(\.startDate)]))) ?? []
        guard let current = periods.last(where: { $0.isCurrent }) else { return nil }
        let connections = (try? context.fetch(FetchDescriptor<BankConnection>())) ?? []
        let expenses = (try? context.fetch(FetchDescriptor<Expense>())) ?? []
        let days = PeriodManager.daysLeft(in: current)
        guard Money.isKnown(connections: connections) else {
            // Budget doesn't know your real money, so it can only go by your income and costs.
            let left = PeriodManager.leftToSpend(in: current, expenses: expenses)
            return left > 0
                ? L("You have \(left.asCurrency) left for \(days) \(days == 1 ? L("day") : L("days")), about \((left / Decimal(max(days, 1))).asCurrency) a day.")
                : L("You're \((-left).asCurrency) over budget this period.")
        }
        guard let numbers = load(context: context)?.numbers else { return nil }
        let usesBudgets = UserDefaults.standard.object(forKey: HomeAssistant.homeUsesBudgetsKey) as? Bool ?? true
        return numbers.summary(payday: current.endDate, usesBudgets: usesBudgets && current.totalBudgets > 0, days: days)
    }

    func summary(payday: Date, usesBudgets: Bool, days: Int) -> String {
        let left = leftAtPayday(useBudgets: usesBudgets)
        let start = left >= 0
            ? L("You'll have \(left.asCurrency) left at payday, \(payday.shortDayTitle).")
            : L("You'll be \((-left).asCurrency) short at payday, \(payday.shortDayTitle).")
        return start + " " + advice(usesBudgets: usesBudgets, days: days)
    }

    /// What you can spend until payday with that choice: the rest of your budgets (never more than
    /// you have), or everything that's free.
    func spendable(usesBudgets: Bool) -> Decimal {
        let free = max(leftAtPayday(useBudgets: false), 0)
        return usesBudgets ? min(max(restOfBudgets, 0), free) : free
    }

    /// The line under what's left at payday. It goes with the choice you made there, so the two
    /// numbers never contradict each other.
    func advice(usesBudgets: Bool, days: Int) -> String {
        let free = leftAtPayday(useBudgets: false)
        func perDay(_ amount: Decimal) -> String {
            days <= 1 ? amount.asCurrency + L(" today") : L("about ") + (amount / Decimal(days)).asCurrency + L(" a day")
        }
        guard free > 0 else {
            return L("Everything you have now still has to go out before payday.")
        }
        guard usesBudgets else {
            return L("This is all you can still spend: ") + perDay(free) + "."
        }
        guard restOfBudgets > 0 else {
            return L("There's nothing left in your budgets, so this is what you keep if you spend nothing more.")
        }
        guard restOfBudgets <= free else {
            return L("Your budgets are more than you have. You can spend ") + perDay(free) + "."
        }
        return L("If you stay within your budgets: ") + perDay(restOfBudgets) + "."
    }

    func leftAtNextPayday(currentUsesBudgets: Bool, nextUsesBudgets: Bool) -> Decimal {
        leftAtPayday(useBudgets: currentUsesBudgets) + nextIncome - nextFixed - nextPlanned
            - (nextUsesBudgets ? nextBudgets : nextSpent)
    }

    @MainActor
    static func make(current: BudgetPeriod, next: BudgetPeriod?, expenses: [Expense], planned: [PlannedPayment],
                     templates: [FixedCostTemplate], categories: [BudgetCategory],
                     withdrawals: [CashWithdrawal], connections: [BankConnection],
                     periods: [BudgetPeriod], goals: [SavingsGoal], trips: [TripBudget] = []) -> SurvivalNumbers {
        let hasBank = connections.contains(where: \.isValid)
        let now = Date.now
        let fixedLeft = (current.fixedCosts ?? []).reduce(0) { total, cost in
            total + FixedCostStatus.stillToPay(cost, templates: templates, hasBank: hasBank, now: now)
        }
        let plannedLeft = planned
            .filter { current.contains($0.date) && !$0.isPaid }
            .reduce(0) { $0 + $1.money }
        let incomeLater = (current.incomes ?? [])
            .filter { $0.isExtra && $0.date > now }
            .reduce(0) { $0 + $1.money }

        let restOfBudgets = PeriodManager.restOfBudgets(in: current, categories: categories, expenses: expenses)

        var nextBudgets: Decimal = 0
        var nextSpent: Decimal = 0
        var nextPlanned: Decimal = 0
        if let next {
            nextSpent = PeriodManager.spent(in: next, expenses: expenses)
            nextBudgets = nextSpent + PeriodManager.restOfBudgets(in: next, categories: categories, expenses: expenses)
            nextPlanned = planned.filter { next.contains($0.date) }.reduce(0) { $0 + $1.money }
        }

        let setAside = SetAside.items(current: current, periods: periods, templates: templates, goals: goals,
                                      hasBank: hasBank, trips: trips, expenses: expenses,
                                      now: now).reduce(Decimal(0)) { $0 + $1.amount }
        let calendar = Calendar.current
        let elapsed = (calendar.dateComponents([.day], from: calendar.startOfDay(for: current.startDate),
                                               to: calendar.startOfDay(for: now)).day ?? 0) + 1
        let perDay = elapsed >= 4
            ? (PeriodManager.spent(in: current, expenses: expenses) / Decimal(elapsed)).roundedToCents : nil

        return SurvivalNumbers(
            bank: Money.bankTotal(connections: connections),
            cash: CashWallet.balance(expenses: expenses, withdrawals: withdrawals, planned: planned),
            fixedStillToPay: fixedLeft,
            plannedStillToPay: plannedLeft,
            incomeStillToCome: incomeLater,
            restOfBudgets: restOfBudgets,
            next: next,
            nextIncome: next?.totalIncome ?? 0,
            nextFixed: next?.totalFixedCosts ?? 0,
            nextPlanned: nextPlanned,
            nextBudgets: nextBudgets,
            nextSpent: nextSpent,
            setAside: setAside,
            spentPerDay: perDay
        )
    }
}

// MARK: - "Can I make it?" on Home

/// Screens that open from Home's cards. They're shown by Home itself (not by a row in its list).
enum HomeDestination: Hashable {
    case money
    case stillToPay(BudgetPeriod)
    case budgets(BudgetPeriod)
    case setAside(BudgetPeriod)
    case afford
    case dayByDay(BudgetPeriod)
}

/// Your real money now, what still goes out, and what's left at the next two paydays.
/// For each period you choose: spend nothing more, or use your budgets.
struct SurvivalSections: View {
    @Binding var destination: HomeDestination?
    /// Looking at the next period: its sum is shown open.
    var showsNextOpen = false

    @Query(sort: \BudgetPeriod.startDate) private var periods: [BudgetPeriod]
    @Query private var expenses: [Expense]
    @Query(sort: \PlannedPayment.date) private var planned: [PlannedPayment]
    @Query private var templates: [FixedCostTemplate]
    @Query(sort: \BudgetCategory.sortOrder) private var categories: [BudgetCategory]
    @Query private var withdrawals: [CashWithdrawal]
    @Query private var connections: [BankConnection]
    @Query private var goals: [SavingsGoal]
    @Query private var trips: [TripBudget]

    @AppStorage("surviveCurrentUsesBudgets") private var currentUsesBudgets = true
    @AppStorage("surviveNextUsesBudgets") private var nextUsesBudgets = true
    @AppStorage("surviveNextIsOpen") private var nextIsOpen = false
    /// Read so the numbers update when the balance or the cash count changes.
    @AppStorage("bankBalanceUpdated") private var bankUpdated: Double = 0
    @AppStorage("cashOnHandUpdated") private var cashCounted: Double = 0

    var body: some View {
        // Read, so the numbers update when the bank balance or the cash count changes.
        let _ = bankUpdated + cashCounted
        if let current = periods.last(where: { $0.isCurrent }) {
            let next = periods.first { $0.startDate >= current.endDate }
            let numbers = SurvivalNumbers.make(current: current, next: next, expenses: expenses, planned: planned,
                                               templates: templates, categories: categories,
                                               withdrawals: withdrawals, connections: connections,
                                               periods: periods, goals: goals, trips: trips)
            if Money.isKnown(connections: connections) {
                Section {
                    PaydayCard(period: current, numbers: numbers, usesBudgets: $currentUsesBudgets,
                               updated: hasBank ? Money.bankUpdated : nil, destination: $destination)
                } header: {
                    Text("Can I make it?")
                }
                if let next {
                    nextSection(next: next, current: current, numbers: numbers)
                }
            } else {
                unknownSection
            }
        }
    }

    private var hasBank: Bool { connections.contains { $0.isValid } }

    /// Without your money there's no answer, so ask for that first.
    private var unknownSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                Text("How much do you have now?")
                    .font(.headline)
                Text("Fill in what's in your bank and your wallet, and see here what you'll have left at payday.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Button("Fill in my money") { destination = .money }
                    .buttonStyle(.borderedProminent)
            }
            .padding(.vertical, 4)
        } header: {
            Text("Can I make it?")
        }
    }

    // MARK: Next period

    /// One line with the answer; tap it to see how it's made up.
    private func nextSection(next: BudgetPeriod, current: BudgetPeriod, numbers: SurvivalNumbers) -> some View {
        let left = numbers.leftAtNextPayday(currentUsesBudgets: currentUsesBudgets, nextUsesBudgets: nextUsesBudgets)
        return Section {
            DisclosureGroup(isExpanded: Binding(get: { nextIsOpen || showsNextOpen }, set: { nextIsOpen = $0 })) {
                nextRows(next: next, current: current, numbers: numbers)
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: left >= 0 ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(left >= 0 ? Color.green : Color.red)
                        .contentTransition(.symbolEffect(.replace))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("And the payday after")
                        Text(next.endDate.shortDayTitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    AmountText(amount: left)
                        .fontWeight(.semibold)
                        .foregroundStyle(left >= 0 ? Color.primary : Color.red)
                }
            }
        }
    }

    @ViewBuilder
    private func nextRows(next: BudgetPeriod, current: BudgetPeriod, numbers: SurvivalNumbers) -> some View {
        Picker("Next period", selection: $nextUsesBudgets.animation(.budgetChange)) {
            Text("Use my budgets").tag(true)
            Text("Spend nothing").tag(false)
        }
        .pickerStyle(.segmented)
        AmountRow(title: L("Left at payday, ") + current.endDate.shortDayTitle,
                  amount: numbers.leftAtPayday(useBudgets: currentUsesBudgets))
        NavigationLink {
            PeriodIncomeView(period: next)
        } label: {
            AmountRow(title: L("Income"), amount: numbers.nextIncome, sign: "+ ")
        }
        NavigationLink {
            PeriodFixedCostsView(period: next)
        } label: {
            AmountRow(title: L("Fixed costs"), amount: numbers.nextFixed, sign: "− ")
        }
        NavigationLink {
            PlannedPaymentsView(period: next)
        } label: {
            AmountRow(title: L("Planned payments"), amount: numbers.nextPlanned, sign: "− ")
        }
        if nextUsesBudgets {
            NavigationLink {
                PeriodBudgetsView(period: next)
            } label: {
                AmountRow(title: L("Your budgets"), amount: numbers.nextBudgets, sign: "− ")
            }
        } else if numbers.nextSpent > 0 {
            AmountRow(title: L("Already spent"), amount: numbers.nextSpent, sign: "− ")
        }
    }
}

/// The answer first (what's left at payday), then the sum it comes from. Tap a part to see it.
private struct PaydayCard: View {
    let period: BudgetPeriod
    let numbers: SurvivalNumbers
    @Binding var usesBudgets: Bool
    /// When the bank balance was last fetched.
    let updated: Date?
    @Binding var destination: HomeDestination?

    private var left: Decimal { numbers.leftAtPayday(useBudgets: usesBudgets) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(L("Left at payday, ") + period.endDate.shortDayTitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Spacer()
                    status
                }
                AmountText(amount: left)
                    .font(.system(size: 42, weight: .bold, design: .rounded))
                    .foregroundStyle(left < 0 ? Color.red : Color.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                Text(perDayText)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 8) {
                AmountTile(title: L("Money now"), icon: "building.columns.fill", color: .blue,
                           amount: numbers.moneyNow, note: moneyNote) { destination = .money }
                AmountTile(title: L("Still going out"), icon: "arrow.up.right", color: .orange,
                           amount: numbers.stillGoingOut, sign: "− ", note: L("Fixed, planned")) {
                    destination = .stillToPay(period)
                }
                if usesBudgets {
                    AmountTile(title: L("Rest of budgets"), icon: "chart.pie.fill", color: .green,
                               amount: numbers.restOfBudgets, sign: "− ", note: L("Not spent yet")) {
                        destination = .budgets(period)
                    }
                    .transition(.scale(scale: 0.9).combined(with: .opacity))
                }
            }
            .fixedSize(horizontal: false, vertical: true)

            if numbers.setAside > 0 {
                Button {
                    destination = .setAside(period)
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "lock.fill")
                            .font(.caption)
                            .foregroundStyle(.indigo)
                        Text("Set aside, not to spend")
                        Spacer()
                        AmountText(amount: numbers.setAside, sign: "− ")
                            .fontWeight(.semibold)
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    .font(.footnote)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            Picker("Until payday", selection: $usesBudgets.animation(.budgetChange)) {
                Text("Use my budgets").tag(true)
                Text("Spend nothing more").tag(false)
            }
            .pickerStyle(.segmented)

            if let pace = numbers.paceText(days: PeriodManager.daysLeft(in: period)) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "chart.line.uptrend.xyaxis")
                    Text(pace)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(.caption)
                .foregroundStyle((numbers.leftAtPace(days: PeriodManager.daysLeft(in: period)) ?? 0) < 0
                                 ? Color.orange : Color.secondary)
            }

            HStack(spacing: 8) {
                shortcut(L("Can I afford it?"), icon: "questionmark.circle.fill") { destination = .afford }
                shortcut(L("Day by day"), icon: "chart.xyaxis.line") { destination = .dayByDay(period) }
            }
        }
        .padding(.vertical, 6)
    }

    private func shortcut(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                Text(title).lineLimit(1).minimumScaleFactor(0.8)
            }
            .font(.footnote.weight(.semibold))
            .foregroundStyle(Color.accentColor)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(PressableStyle())
    }

    private var status: some View {
        let isFine = left >= 0
        // Not a Label: in a list, that one stretches to the row.
        return HStack(spacing: 4) {
            Image(systemName: isFine ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .contentTransition(.symbolEffect(.replace))
            Text(isFine ? "You'll make it" : "Not enough")
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(isFine ? Color.green : Color.red)
        .lineLimit(1)
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background((isFine ? Color.green : Color.red).opacity(0.14), in: Capsule())
        .layoutPriority(1)
    }

    private var moneyNote: String {
        guard let updated else { return L("Bank and cash") }
        return updated.formatted(.relative(presentation: .named))
    }

    private var perDayText: String {
        // Without any budgets, "Use my budgets" is the same as spending nothing more.
        numbers.advice(usesBudgets: usesBudgets && period.totalBudgets > 0, days: PeriodManager.daysLeft(in: period))
    }
}

// MARK: - Money now (details)

struct MoneyNowView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \BankConnection.createdAt) private var connections: [BankConnection]
    @Query private var expenses: [Expense]
    @Query private var withdrawals: [CashWithdrawal]
    @Query private var planned: [PlannedPayment]
    @AppStorage("bankBalanceUpdated") private var bankUpdated: Double = 0
    @AppStorage("cashOnHandUpdated") private var cashCounted: Double = 0

    @State private var countingCash = false
    @State private var editingManualBank = false
    @State private var isRefreshing = false
    @State private var refreshFailed = false

    private var hasBank: Bool { connections.contains { $0.isValid } }

    private var accounts: [BankAccountLink] {
        connections.filter(\.isValid).flatMap { $0.accounts ?? [] }.filter(\.isEnabled)
    }

    var body: some View {
        let _ = bankUpdated + cashCounted
        let balances = Money.accountBalances
        let excluded = Money.excludedAccounts
        let bank = Money.bankTotal(connections: connections)
        let cash = CashWallet.balance(expenses: expenses, withdrawals: withdrawals, planned: planned)

        List {
            Section {
                AmountHeader(title: L("Bank and cash together"), amount: (bank ?? 0) + cash,
                             note: hasBank ? Money.bankUpdated.map { L("Updated ") + $0.formatted(.relative(presentation: .named)) } : nil)
            }

            if hasBank {
                Section {
                    ForEach(accounts) { account in
                        Toggle(isOn: Binding(get: { !excluded.contains(account.uid) },
                                             set: { Money.setExcluded(account.uid, !$0) })) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(account.displayName)
                                Text(balances[account.uid].map { $0.asCurrency } ?? L("No balance yet"))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                            }
                        }
                    }
                    Button {
                        Task { await refresh() }
                    } label: {
                        if isRefreshing {
                            ProgressView()
                        } else {
                            Label("Update balances now", systemImage: "arrow.clockwise")
                        }
                    }
                    .disabled(isRefreshing)
                    if refreshFailed {
                        Text("Your bank didn't return a balance. Try again later.")
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                } header: {
                    Text("Bank")
                } footer: {
                    Text("Updated automatically every time Budget syncs with your bank. Switch off accounts you don't want to count, like a savings account.")
                }
            } else {
                Section {
                    Button {
                        editingManualBank = true
                    } label: {
                        LabeledContent("All bank accounts") {
                            HStack(spacing: 6) {
                                Text(Money.manualBank.map { $0.asCurrency } ?? L("Not set")).monospacedDigit()
                                Image(systemName: "pencil").foregroundStyle(.secondary)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                } header: {
                    Text("Bank")
                } footer: {
                    Text("Connect your bank in Settings to have this update by itself.")
                }
            }

            Section {
                Button {
                    countingCash = true
                } label: {
                    LabeledContent("In your wallet") {
                        HStack(spacing: 6) {
                            Text(CashWallet.countedAt == nil ? L("Not counted yet") : cash.asCurrency).monospacedDigit()
                            Image(systemName: "pencil").foregroundStyle(.secondary)
                        }
                    }
                }
                .buttonStyle(.plain)
                NavigationLink {
                    CashWalletView()
                } label: {
                    Text("Cash details")
                }
            } header: {
                Text("Cash")
            }
        }
        .navigationTitle("Money now")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $countingCash) {
            AmountSheet(title: L("Count your cash"),
                        message: L("From now on, cash payments come off it and ATM withdrawals are added."),
                        initial: CashWallet.countedAt == nil ? nil : cash) { value in
                CashWallet.setCounted(value)
            }
        }
        .sheet(isPresented: $editingManualBank) {
            AmountSheet(title: L("Bank accounts"),
                        message: L("What's on your bank accounts now, without savings."),
                        initial: Money.manualBank) { value in
                Money.setManualBank(value)
            }
        }
        .refreshable {
            BankSync.syncNow(context: context)
        }
    }

    private func refresh() async {
        isRefreshing = true
        refreshFailed = false
        let ok = await Money.refreshBankBalance(context: context)
        refreshFailed = !ok
        isRefreshing = false
    }
}

// MARK: - Still to pay this period

struct StillToPayView: View {
    let period: BudgetPeriod

    @Environment(\.modelContext) private var context
    @Query private var templates: [FixedCostTemplate]
    @Query(sort: \PlannedPayment.date) private var planned: [PlannedPayment]
    @Query private var connections: [BankConnection]

    private var hasBank: Bool { connections.contains { $0.isValid } }

    var body: some View {
        // What still has to be paid comes first, what's done goes to the bottom.
        let allCosts = period.sortedFixedCosts
        let costs = inOrder(allCosts.filter { !isPaid($0) }) + inOrder(allCosts.filter { isPaid($0) })
        let inPeriod = planned.filter { period.contains($0.date) }
        let payments = inPeriod.filter { !$0.isPaid } + inPeriod.filter { $0.isPaid }

        let fixed = FixedCostStatus.progress(allCosts, templates: templates, hasBank: hasBank)
        let plannedProgress = PaymentProgress(planned: inPeriod)
        // Counted on Home too, so both show the same amount.
        let incomeLater = (period.incomes ?? [])
            .filter { $0.isExtra && $0.date > .now }
            .reduce(Decimal(0)) { $0 + $1.money }

        List {
            Section {
                AmountHeader(title: L("Still going out before payday"),
                             amount: fixed.left + plannedProgress.left - incomeLater)
                AmountRow(title: L("Fixed costs"), amount: fixed.left)
                AmountRow(title: L("Planned payments"), amount: plannedProgress.left)
                if incomeLater > 0 {
                    AmountRow(title: L("Extra income still to come"), amount: incomeLater, sign: "− ")
                }
            }

            Section {
                if costs.isEmpty {
                    Text("No fixed costs in this period.")
                        .foregroundStyle(.secondary)
                } else {
                    PaymentProgressRow(progress: fixed)
                }
                ForEach(costs) { cost in
                    fixedRow(cost)
                }
            } header: {
                Text("Fixed costs")
            } footer: {
                Text("In the order they go out. Paid ones are recognised from your bank, or guessed from their usual date. Tap the circle to change it.")
            }

            Section {
                if payments.isEmpty {
                    Text("No planned payments in this period.")
                        .foregroundStyle(.secondary)
                } else {
                    PaymentProgressRow(progress: plannedProgress)
                }
                ForEach(payments) { payment in
                    PlannedPaymentRow(payment: payment)
                }
            } header: {
                Text("Planned payments")
            }
        }
        .navigationTitle("Still going out")
        .navigationBarTitleDisplayMode(.inline)
    }

    /// By the day they go out; without a date at the end.
    private func inOrder(_ costs: [PeriodFixedCost]) -> [PeriodFixedCost] {
        costs.map { ($0, FixedCostStatus.day(of: $0, templates: templates) ?? .distantFuture) }
            .sorted { $0.1 < $1.1 }
            .map(\.0)
    }

    private func isPaid(_ cost: PeriodFixedCost) -> Bool {
        FixedCostStatus.isPaid(cost, templates: templates, hasBank: hasBank)
    }

    private func fixedRow(_ cost: PeriodFixedCost) -> some View {
        let left = FixedCostStatus.stillToPay(cost, templates: templates, hasBank: hasBank)
        let paid = left <= 0
        return HStack(spacing: 12) {
            Menu {
                Button {
                    setPaid(cost, paid: true, unpaid: false)
                } label: {
                    Label("Paid", systemImage: cost.markedPaid ? "checkmark" : "checkmark.circle")
                }
                Button {
                    setPaid(cost, paid: false, unpaid: true)
                } label: {
                    Label("Not paid yet", systemImage: cost.markedUnpaid ? "checkmark" : "circle")
                }
                Button {
                    setPaid(cost, paid: false, unpaid: false)
                } label: {
                    Label("Automatic (bank and date)", systemImage: !cost.markedPaid && !cost.markedUnpaid ? "checkmark" : "wand.and.stars")
                }
            } label: {
                Image(systemName: paid ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(paid ? Color.green : Color.secondary)
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(paid ? "Paid" : "Not paid yet")
            VStack(alignment: .leading, spacing: 2) {
                Text(cost.name)
                Text(statusText(cost, left: left))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            // The whole amount, so the list adds up to the total above it.
            AmountText(amount: cost.money)
                .foregroundStyle(paid ? Color.secondary : Color.primary)
        }
    }

    private func setPaid(_ cost: PeriodFixedCost, paid: Bool, unpaid: Bool) {
        Haptics.light()
        withAnimation(.budgetChange) {
            cost.markedPaid = paid
            cost.markedUnpaid = unpaid
            context.saveOrReport()
        }
        Notifications.rescheduleFixedCosts(context: context)
    }

    private func statusText(_ cost: PeriodFixedCost, left: Decimal) -> String {
        if cost.markedPaid { return L("Paid, ticked off by you") }
        if left <= 0 {
            guard cost.paidMoney > 0 else { return L("Probably paid (its usual date has passed)") }
            // The bank can take a little more or less than planned.
            return L("Paid, seen at your bank") + (cost.paidMoney == cost.money ? "" : ": " + cost.paidMoney.asCurrency)
        }
        if cost.paidMoney > 0 { return cost.paidMoney.asCurrency + L(" paid, ") + left.asCurrency + L(" to go") }
        // Weekly costs: part of the period has passed.
        let status = left < cost.money ? L("about ") + left.asCurrency + L(" to go") : L("not paid yet")
        guard let day = FixedCostStatus.day(of: cost, templates: templates) else {
            return status.capitalizedFirst
        }
        let isLate = day < Calendar.current.startOfDay(for: .now)
        return (isLate ? L("Usually ") : "") + day.shortDayTitle + " · " + status
    }
}

/// Total, paid and still to pay next to each other, with a bar that fills up as you pay.
private struct PaymentProgressRow: View {
    let progress: PaymentProgress

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 8) {
                column(L("Total"), progress.total)
                column(L("Paid"), progress.paid, color: progress.paid > 0 ? .green : .primary)
                column(L("Still to pay"), progress.left)
            }
            FillBar(fraction: progress.paid.fraction(of: progress.total), color: .green)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    private func column(_ title: String, _ amount: Decimal, color: Color = .primary) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            AmountText(amount: amount)
                .font(.headline)
                .foregroundStyle(color)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.65)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
