import SwiftUI
import SwiftData

// MARK: - Money you have now

/// Your real money: bank balances (fetched on every sync and remembered) plus cash.
@MainActor
enum Money {
    static let bankUpdatedKey = "bankBalanceUpdated"
    private static let balancesKey = "bankBalancesByAccount"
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
        var found = false
        for connection in connections {
            for account in connection.accounts ?? [] where account.isEnabled {
                if let money = try? await client.balance(accountUID: account.uid, booked: true) {
                    balances[account.uid] = money.amount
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
        if template.mode == .spread { return cost.money }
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

    var moneyNow: Decimal { (bank ?? 0) + cash }

    var stillGoingOut: Decimal { fixedStillToPay + plannedStillToPay - incomeStillToCome }

    func leftAtPayday(useBudgets: Bool) -> Decimal {
        moneyNow - stillGoingOut - (useBudgets ? restOfBudgets : 0)
    }

    func leftAtNextPayday(currentUsesBudgets: Bool, nextUsesBudgets: Bool) -> Decimal {
        leftAtPayday(useBudgets: currentUsesBudgets) + nextIncome - nextFixed - nextPlanned
            - (nextUsesBudgets ? nextBudgets : nextSpent)
    }

    @MainActor
    static func make(current: BudgetPeriod, next: BudgetPeriod?, expenses: [Expense], planned: [PlannedPayment],
                     templates: [FixedCostTemplate], categories: [BudgetCategory],
                     withdrawals: [CashWithdrawal], connections: [BankConnection]) -> SurvivalNumbers {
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

        var restOfBudgets: Decimal = 0
        for category in categories {
            let budget = current.budget(for: category)
            guard budget > 0 else { continue }
            let spent = PeriodManager.spent(in: current, category: category, expenses: expenses)
            restOfBudgets += max(0, budget - spent)
        }

        var nextBudgets: Decimal = 0
        var nextSpent: Decimal = 0
        var nextPlanned: Decimal = 0
        if let next {
            nextSpent = PeriodManager.spent(in: next, expenses: expenses)
            nextBudgets = nextSpent
            for category in categories {
                let budget = next.budget(for: category)
                guard budget > 0 else { continue }
                let spent = PeriodManager.spent(in: next, category: category, expenses: expenses)
                nextBudgets += max(0, budget - spent)
            }
            nextPlanned = planned.filter { next.contains($0.date) }.reduce(0) { $0 + $1.money }
        }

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
            nextSpent: nextSpent
        )
    }
}

// MARK: - "Can I make it?" on Home

/// Your real money now, what still goes out, and what's left at the next two paydays.
/// For each period you choose: spend nothing more, or use your budgets.
struct SurvivalSections: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \BudgetPeriod.startDate) private var periods: [BudgetPeriod]
    @Query private var expenses: [Expense]
    @Query(sort: \PlannedPayment.date) private var planned: [PlannedPayment]
    @Query private var templates: [FixedCostTemplate]
    @Query(sort: \BudgetCategory.sortOrder) private var categories: [BudgetCategory]
    @Query private var withdrawals: [CashWithdrawal]
    @Query private var connections: [BankConnection]

    @AppStorage("surviveCurrentUsesBudgets") private var currentUsesBudgets = true
    @AppStorage("surviveNextUsesBudgets") private var nextUsesBudgets = true
    /// Read so the numbers update when the balance or the cash count changes.
    @AppStorage("bankBalanceUpdated") private var bankUpdated: Double = 0
    @AppStorage("cashOnHandUpdated") private var cashCounted: Double = 0

    private var hasBank: Bool { connections.contains { $0.isValid } }

    var body: some View {
        // Read, so the numbers update when the bank balance or the cash count changes.
        let _ = bankUpdated + cashCounted
        if let current = periods.last(where: { $0.isCurrent }) {
            let next = periods.first { $0.startDate >= current.endDate }
            let numbers = SurvivalNumbers.make(current: current, next: next, expenses: expenses, planned: planned,
                                               templates: templates, categories: categories,
                                               withdrawals: withdrawals, connections: connections)
            currentSection(current: current, numbers: numbers)
            nextSection(current: current, numbers: numbers)
        }
    }

    // MARK: This period

    private func currentSection(current: BudgetPeriod, numbers: SurvivalNumbers) -> some View {
        let left = numbers.leftAtPayday(useBudgets: currentUsesBudgets)
        return Section {
            NavigationLink {
                MoneyNowView()
            } label: {
                if Money.isKnown(connections: connections) {
                    AmountRow(title: "Money now", subtitle: moneySubtitle(numbers), amount: numbers.moneyNow)
                } else {
                    Label("Fill in your money (bank and cash)", systemImage: "exclamationmark.circle")
                        .foregroundStyle(.orange)
                }
            }
            NavigationLink {
                StillToPayView(period: current)
            } label: {
                AmountRow(title: "Still going out", subtitle: "Fixed costs and planned payments not paid yet",
                          amount: numbers.stillGoingOut, sign: "− ")
            }
            Picker("This period", selection: $currentUsesBudgets) {
                Text("Spend nothing more").tag(false)
                Text("Use my budgets").tag(true)
            }
            .pickerStyle(.segmented)
            if currentUsesBudgets {
                AmountRow(title: "Rest of your budgets", amount: numbers.restOfBudgets, sign: "− ")
            }
            resultRow(title: "Left at payday, " + current.endDate.shortDayTitle, amount: left)
        } header: {
            Text("Can I make it? · This period")
        } footer: {
            Text(perDayText(current: current, numbers: numbers))
        }
    }

    // MARK: Next period

    @ViewBuilder
    private func nextSection(current: BudgetPeriod, numbers: SurvivalNumbers) -> some View {
        if let next = numbers.next {
            let left = numbers.leftAtNextPayday(currentUsesBudgets: currentUsesBudgets,
                                                nextUsesBudgets: nextUsesBudgets)
            Section {
                AmountRow(title: "Left at payday, " + current.endDate.shortDayTitle,
                          amount: numbers.leftAtPayday(useBudgets: currentUsesBudgets))
                NavigationLink {
                    PeriodIncomeView(period: next)
                } label: {
                    AmountRow(title: "Income", amount: numbers.nextIncome, sign: "+ ")
                }
                NavigationLink {
                    PeriodFixedCostsView(period: next)
                } label: {
                    AmountRow(title: "Fixed costs", amount: numbers.nextFixed, sign: "− ")
                }
                NavigationLink {
                    PlannedPaymentsView(period: next)
                } label: {
                    AmountRow(title: "Planned payments", amount: numbers.nextPlanned, sign: "− ")
                }
                Picker("Next period", selection: $nextUsesBudgets) {
                    Text("Spend nothing").tag(false)
                    Text("Use my budgets").tag(true)
                }
                .pickerStyle(.segmented)
                if nextUsesBudgets {
                    AmountRow(title: "Your budgets", amount: numbers.nextBudgets, sign: "− ")
                } else if numbers.nextSpent > 0 {
                    AmountRow(title: "Already spent", amount: numbers.nextSpent, sign: "− ")
                }
                resultRow(title: "Left at payday, " + next.endDate.shortDayTitle, amount: left)
            } header: {
                Text("Next period · " + AppFormat.periodTitle(start: next.startDate, lastDay: next.lastDay))
            }
        } else {
            Section {
                Button {
                    PeriodManager.planNextPeriod(after: current, context: context)
                } label: {
                    Label("Plan the next period too", systemImage: "calendar.badge.plus")
                }
            } footer: {
                Text("See whether you'll make it through the next period as well, with its own income and planned payments.")
            }
        }
    }

    // MARK: Parts

    private func resultRow(title: String, amount: Decimal) -> some View {
        HStack {
            Image(systemName: amount >= 0 ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(amount >= 0 ? Color.green : Color.red)
            Text(title)
                .fontWeight(.semibold)
            Spacer()
            Text(amount.asCurrency)
                .font(.title3.weight(.bold))
                .monospacedDigit()
                .foregroundStyle(amount >= 0 ? Color.primary : Color.red)
        }
        .padding(.vertical, 4)
    }

    private func moneySubtitle(_ numbers: SurvivalNumbers) -> String {
        var parts: [String] = []
        if let bank = numbers.bank {
            parts.append("Bank " + bank.asCurrency)
        }
        parts.append("Cash " + numbers.cash.asCurrency)
        if hasBank, let updated = Money.bankUpdated {
            parts.append(updated.formatted(.relative(presentation: .named)))
        }
        return parts.joined(separator: " · ")
    }

    private func perDayText(current: BudgetPeriod, numbers: SurvivalNumbers) -> String {
        let free = numbers.leftAtPayday(useBudgets: false)
        let days = PeriodManager.daysLeft(in: current)
        guard free > 0, days > 0 else {
            return "Your money now minus everything that still has to go out before payday."
        }
        return "Free to spend now: " + free.asCurrency + ", about "
            + (free / Decimal(days)).asCurrency + " a day for \(days) days."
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
            if hasBank {
                Section {
                    ForEach(accounts) { account in
                        Toggle(isOn: Binding(get: { !excluded.contains(account.uid) },
                                             set: { Money.setExcluded(account.uid, !$0) })) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(account.displayName)
                                Text(balances[account.uid].map { $0.asCurrency } ?? "No balance yet")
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
                                Text(Money.manualBank.map { $0.asCurrency } ?? "Not set").monospacedDigit()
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
                            Text(CashWallet.countedAt == nil ? "Not counted" : cash.asCurrency).monospacedDigit()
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

            Section {
                AmountRow(title: "Money now", amount: (bank ?? 0) + cash)
                    .fontWeight(.semibold)
            }
        }
        .navigationTitle("Money now")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $countingCash) {
            AmountSheet(title: "Count your cash",
                        message: "From now on, cash payments come off it and ATM withdrawals are added.",
                        initial: CashWallet.countedAt == nil ? nil : cash) { value in
                CashWallet.setCounted(value)
            }
        }
        .sheet(isPresented: $editingManualBank) {
            AmountSheet(title: "Bank accounts",
                        message: "What's on your bank accounts now, without savings.",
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
        let costs = period.sortedFixedCosts
        let open = planned.filter { period.contains($0.date) && !$0.isPaid }

        List {
            Section {
                ForEach(costs) { cost in
                    fixedRow(cost)
                }
            } header: {
                Text("Fixed costs")
            } footer: {
                Text("Paid ones are recognised from your bank, or guessed from their usual date. Tap the circle to change it.")
            }

            Section {
                if open.isEmpty {
                    Text("No planned payments left in this period.")
                        .foregroundStyle(.secondary)
                }
                ForEach(open) { payment in
                    PlannedPaymentRow(payment: payment)
                }
            } header: {
                Text("Planned payments")
            }
        }
        .navigationTitle("Still going out")
        .navigationBarTitleDisplayMode(.inline)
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
            Text(left.asCurrency)
                .monospacedDigit()
                .foregroundStyle(paid ? Color.secondary : Color.primary)
        }
    }

    private func setPaid(_ cost: PeriodFixedCost, paid: Bool, unpaid: Bool) {
        cost.markedPaid = paid
        cost.markedUnpaid = unpaid
        context.saveOrReport()
        Notifications.rescheduleFixedCosts(context: context)
    }

    private func statusText(_ cost: PeriodFixedCost, left: Decimal) -> String {
        if cost.markedPaid { return "Ticked off by you" }
        if cost.markedUnpaid && cost.paidMoney == 0 { return "Not paid yet (set by you) · " + cost.money.asCurrency }
        if cost.paidMoney > 0 {
            return left <= 0 ? "Paid, seen at your bank" : "Partly paid: " + cost.paidMoney.asCurrency
        }
        return left <= 0 ? "Probably paid (its usual date has passed)" : "Not paid yet · " + cost.money.asCurrency
    }
}
