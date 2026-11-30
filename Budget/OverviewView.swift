import SwiftUI
import SwiftData

struct OverviewView: View {
    @Binding var showingAdd: Bool

    @Environment(\.modelContext) private var context
    @Query(sort: \BudgetCategory.sortOrder) private var categories: [BudgetCategory]
    @Query(sort: \Expense.date, order: .reverse) private var expenses: [Expense]
    @Query(sort: \BudgetPeriod.startDate) private var periods: [BudgetPeriod]
    @Query private var bankConnections: [BankConnection]
    @Query(filter: #Predicate<Expense> { $0.needsReview == true }) private var toReview: [Expense]
    @Query(sort: \SavingsGoal.createdAt) private var goals: [SavingsGoal]
    @Query(sort: \PlannedPayment.date) private var plannedPayments: [PlannedPayment]
    @Query private var withdrawals: [CashWithdrawal]
    /// Read so the cash row updates when you count your cash.
    @AppStorage("cashOnHandUpdated") private var cashCountedAt: Double = 0
    @AppStorage("bankPromptDismissed") private var bankPromptDismissed = false
    @State private var selectedPeriodID: PersistentIdentifier?
    @State private var confirmingEarlyStart = false
    @State private var confirmingRemovePlanned = false
    @State private var showingBankSetup = false
    @State private var showingFixedImport = false
    @State private var showingIncomeImport = false
    @State private var showingTrends = false
    @State private var showingGoals = false
    @State private var showingFixedCheck = false
    @State private var showingTransactionImport = false

    private var hasBankConnection: Bool {
        bankConnections.contains { $0.isValid }
    }

    var body: some View {
        let period = PeriodManager.resolve(selectedPeriodID, in: periods)

        NavigationStack {
            List {
                Section {
                    PeriodSwitcher(periods: periods, selectedID: $selectedPeriodID, allowsPlanning: true)
                }

                if bankConnections.isEmpty && !bankPromptDismissed {
                    bankPrompt
                }

                if !toReview.isEmpty {
                    Section {
                        ReviewBanner(count: toReview.count)
                    }
                }

                if let period {
                    content(for: period)
                } else {
                    Text("No period yet.")
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Overview")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Menu {
                        Button {
                            confirmingEarlyStart = true
                        } label: {
                            Label("Salary came early", systemImage: "forward.end")
                        }
                        .disabled(!canStartEarly)

                        Section {
                            Button {
                                showingTrends = true
                            } label: {
                                Label("Trends", systemImage: "chart.bar")
                            }
                            Button {
                                showingGoals = true
                            } label: {
                                Label("Savings goals", systemImage: "star")
                            }
                            Button {
                                showingFixedCheck = true
                            } label: {
                                Label("Fixed costs check", systemImage: "checklist")
                            }
                        }

                        Section {
                            if hasBankConnection {
                                Button {
                                    showingTransactionImport = true
                                } label: {
                                    Label("Import transactions from bank", systemImage: "square.and.arrow.down")
                                }
                                Button {
                                    showingFixedImport = true
                                } label: {
                                    Label("Import fixed costs from bank", systemImage: "repeat")
                                }
                                Button {
                                    showingIncomeImport = true
                                } label: {
                                    Label("Import income from bank", systemImage: "arrow.down.circle")
                                }
                            }
                            Button {
                                showingBankSetup = true
                            } label: {
                                Label("Bank connections", systemImage: "building.columns")
                            }
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        showingAdd = true
                    } label: {
                        Image(systemName: "plus.circle.fill")
                    }
                    .accessibilityLabel("Add expense")
                }
            }
            .confirmationDialog("Start the next period today?", isPresented: $confirmingEarlyStart,
                                titleVisibility: .visible) {
                Button("Start new period today") { startEarly() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("The current period ends yesterday, and a new period starts today with a check-in. Expenses from today onwards count for the new period.")
            }
            .confirmationDialog("Remove this planned period?", isPresented: $confirmingRemovePlanned,
                                titleVisibility: .visible) {
                Button("Remove", role: .destructive) { removePlannedPeriod() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("The changes you made to its income and fixed costs are removed. Planned payments stay. The period is created again on payday.")
            }
            .navigationDestination(isPresented: $showingBankSetup) {
                BankSettingsView()
            }
            .navigationDestination(isPresented: $showingFixedImport) {
                FixedCostImportView()
            }
            .navigationDestination(isPresented: $showingIncomeImport) {
                IncomeImportView()
            }
            .navigationDestination(isPresented: $showingTrends) {
                TrendsView()
            }
            .navigationDestination(isPresented: $showingGoals) {
                GoalsView()
            }
            .navigationDestination(isPresented: $showingFixedCheck) {
                FixedCostCheckView()
            }
            .navigationDestination(isPresented: $showingTransactionImport) {
                TransactionImportView()
            }
            .safeAreaInset(edge: .bottom) {
                AddExpenseButton { showingAdd = true }
            }
        }
    }

    private var bankPrompt: some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                Label("Connect your bank", systemImage: "building.columns")
                    .font(.headline)
                Text("Import your fixed costs and transactions from ABN AMRO, Revolut and other banks, instead of typing them in.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                HStack {
                    Button("Set up") {
                        showingBankSetup = true
                    }
                    .buttonStyle(.borderedProminent)
                    Button("Not now") {
                        bankPromptDismissed = true
                    }
                    .buttonStyle(.bordered)
                }
            }
            .padding(.vertical, 4)
        }
    }

    // MARK: - Content

    @ViewBuilder
    private func content(for period: BudgetPeriod) -> some View {
        let periodExpenses = PeriodManager.expenses(in: period, from: expenses)
        let spent = periodExpenses.reduce(0) { $0 + $1.amount }

        if period.isUpcoming {
            Section {
                Label("Planned period", systemImage: "calendar.badge.clock")
                    .font(.headline)
                Text("This period starts on \(period.startDate.formatted(.dateTime.day().month(.wide))). Income and fixed costs are copied from your defaults: tap them to change them for this period only. Planned payments on these dates are already included.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Button("Remove this planned period", role: .destructive) {
                    confirmingRemovePlanned = true
                }
            }
        }

        Section {
            LeftToSpendCard(period: period, spent: spent, planned: period.totalPlanned)
        }

        Section {
            NavigationLink {
                PeriodIncomeView(period: period)
            } label: {
                AmountRow(title: "Income", amount: period.totalIncome, sign: "+ ")
            }
            NavigationLink {
                PeriodFixedCostsView(period: period)
            } label: {
                AmountRow(title: "Fixed costs",
                          subtitle: period.totalSavings > 0 ? "incl. \(period.totalSavings.asCurrency) savings" : nil,
                          amount: period.totalFixedCosts, sign: "− ")
            }
            NavigationLink {
                PlannedPaymentsView(period: period)
            } label: {
                AmountRow(title: "Planned payments",
                          subtitle: plannedSubtitle(for: period),
                          amount: period.totalPlanned, sign: "− ")
            }
            AmountRow(title: "Spent", amount: spent, sign: "− ")
            if period.isCurrent {
                NavigationLink {
                    CashWalletView()
                } label: {
                    cashRow
                }
                NavigationLink {
                    CashCheckView(period: period)
                } label: {
                    Label("Check your money", systemImage: "checkmark.seal")
                }
            }
        }

        let insights = Insights.categoryInsights(current: period, periods: periods, expenses: expenses,
                                                 categories: categories)
        if !insights.isEmpty {
            Section {
                ForEach(insights, id: \.self) { text in
                    Label(text, systemImage: "lightbulb")
                        .font(.subheadline)
                }
                NavigationLink {
                    TrendsView()
                } label: {
                    Text("See trends")
                }
            } header: {
                Text("Stands out")
            }
        }

        if !goals.isEmpty {
            Section {
                ForEach(goals) { goal in
                    NavigationLink {
                        GoalsView()
                    } label: {
                        GoalRow(goal: goal, progress: GoalMath.progress(of: goal, periods: periods))
                    }
                }
            } header: {
                Text("Savings goals")
            }
        }

        Section {
            NavigationLink {
                CategoryBreakdownView(period: period)
            } label: {
                Label("Variable vs fixed by category", systemImage: "chart.bar.xaxis")
            }

            ForEach(categories) { category in
                let categorySpent = PeriodManager.spent(in: period, category: category, expenses: expenses)
                let carried = PeriodManager.carriedIn(category: category, period: period,
                                                      periods: periods, expenses: expenses)
                let fixed = PeriodManager.fixedCosts(in: period, category: category)
                NavigationLink {
                    CategoryDetailView(category: category, period: period)
                } label: {
                    BudgetRow(category: category, spent: categorySpent, carried: carried, fixed: fixed)
                }
            }
        } header: {
            Text("Budgets")
        } footer: {
            if let text = budgetFooter(for: period) {
                Text(text)
            }
        }

        if !periodExpenses.isEmpty {
            Section {
                ForEach(periodExpenses.prefix(5)) { expense in
                    ExpenseRow(expense: expense, showDate: true)
                }
            } header: {
                Text("Recent expenses")
            }
        }
    }

    @ViewBuilder
    private var cashRow: some View {
        if cashCountedAt == 0 {
            Label("Count your cash", systemImage: "banknote")
        } else {
            AmountRow(title: "Cash", subtitle: "In your wallet, carries on to the next period",
                      amount: CashWallet.balance(expenses: expenses, withdrawals: withdrawals))
        }
    }

    /// How your budgets compare with what's left after fixed costs and planned payments.
    private func budgetFooter(for period: BudgetPeriod) -> String? {
        var budgeted = 0.0
        for category in categories where category.budget > 0 {
            budgeted += PeriodManager.effectiveBudget(category: category, period: period,
                                                      periods: periods, expenses: expenses)
        }
        guard budgeted > 0 else { return nil }
        let free = period.availableToSpend - budgeted
        let intro = "Your budgets add up to " + budgeted.asCurrency + ". "
        if free >= 0 {
            return intro + free.asCurrency + " of this period isn't assigned to a budget."
        }
        return intro + "That's " + (-free).asCurrency + " more than you have after fixed costs and planned payments."
    }

    /// "Next: Credit card on 21 Dec" or "Nothing planned".
    private func plannedSubtitle(for period: BudgetPeriod) -> String {
        let inPeriod = plannedPayments.filter { period.contains($0.date) }
        if inPeriod.isEmpty {
            return "Nothing planned · tap to add"
        }
        if let next = inPeriod.first(where: { !$0.isPaid }) {
            return "Next: " + next.name + " on " + next.date.formatted(.dateTime.day().month(.abbreviated))
        }
        return "All paid"
    }

    // MARK: - Salary came early

    private var currentPeriod: BudgetPeriod? {
        periods.last { $0.isCurrent }
    }

    private var canStartEarly: Bool {
        guard let current = currentPeriod else { return false }
        return !Calendar.current.isDateInToday(current.startDate)
    }

    private func removePlannedPeriod() {
        guard let period = PeriodManager.resolve(selectedPeriodID, in: periods), period.isUpcoming else { return }
        selectedPeriodID = nil
        PeriodManager.removePlannedPeriod(period, context: context)
    }

    private func startEarly() {
        guard let current = currentPeriod else { return }
        PeriodManager.startNextPeriodEarly(current: current, context: context)
        selectedPeriodID = nil
    }
}

// MARK: - Left to spend

private struct LeftToSpendCard: View {
    let period: BudgetPeriod
    let spent: Double
    /// Passed in (instead of read from the period) so the card updates when planned payments change.
    let planned: Double

    private var left: Double { period.totalIncome - period.totalFixedCosts - planned - spent }

    private var title: String {
        period.endDate <= .now ? "Left over" : "Left to spend"
    }

    private func forecastText(_ left: Double) -> String {
        left >= 0
            ? "At this pace you'll have about \(left.asCurrency) left at payday"
            : "At this pace you'll be about \((-left).asCurrency) short at payday"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Text(left.asCurrency)
                .font(.system(size: 36, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(left < 0 ? Color.red : Color.primary)
                .contentTransition(.numericText())

            if period.isCurrent {
                let days = PeriodManager.daysLeft(in: period)
                let dayWord = days == 1 ? "day" : "days"
                if left > 0 {
                    Label("About \((left / Double(days)).asCurrency) per day for \(days) \(dayWord)",
                          systemImage: "calendar")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                if let forecast = Insights.forecast(period: period, spent: spent) {
                    Label(forecastText(forecast.left), systemImage: "chart.line.uptrend.xyaxis")
                        .font(.caption)
                        .foregroundStyle(forecast.left < 0 ? Color.red : Color.secondary)
                }
                Label("Next payday: \(period.endDate.shortDayTitle)", systemImage: "banknote")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 6)
        .animation(.default, value: left)
    }
}

private struct BudgetRow: View {
    let category: BudgetCategory
    let spent: Double
    let carried: Double
    let fixed: Double

    private var budget: Double { category.budget + carried }

    private var fixedNote: String {
        "Fixed \(fixed.asCurrency) · Total \((spent + fixed).asCurrency)"
    }

    private var carryNote: String {
        carried > 0
            ? "incl. \(carried.asCurrency) carried over"
            : "\((-carried).asCurrency) overspent last period"
    }

    var body: some View {
        HStack(spacing: 12) {
            CategoryIcon(category: category)
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(category.name)
                    Spacer()
                    Text(spent.asCurrency)
                        .monospacedDigit()
                        .fontWeight(.medium)
                        .foregroundStyle(budget > 0 && spent > budget ? Color.red : Color.primary)
                }
                BudgetBar(spent: spent, budget: budget, color: category.color)
                if carried != 0 {
                    Text(carryNote)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                if fixed > 0 {
                    Text(fixedNote)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
        }
        .padding(.vertical, 4)
    }
}
