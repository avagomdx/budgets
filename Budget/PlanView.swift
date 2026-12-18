import SwiftUI
import SwiftData

/// The Plan tab: everything that goes into a period (income, fixed costs, planned payments, budgets),
/// your savings and cash, and insights. Go to the next period to plan ahead.
struct PlanView: View {
    @Query(sort: \BudgetPeriod.startDate) private var periods: [BudgetPeriod]
    @Query private var expenses: [Expense]
    @Query(sort: \PlannedPayment.date) private var plannedPayments: [PlannedPayment]
    @Query(sort: \BudgetCategory.sortOrder) private var categories: [BudgetCategory]
    @Query private var templates: [FixedCostTemplate]
    @Query private var goals: [SavingsGoal]
    @Query private var connections: [BankConnection]
    @Query private var withdrawals: [CashWithdrawal]
    /// Read so the cash row updates when you count your cash.
    @AppStorage("cashOnHandUpdated") private var cashCountedAt: Double = 0
    @State private var selectedPeriodID: PersistentIdentifier?

    private var hasBank: Bool {
        connections.contains { $0.isValid }
    }

    var body: some View {
        let period = PeriodManager.resolve(selectedPeriodID, in: periods)

        NavigationStack {
            List {
                Section {
                    PeriodSwitcher(periods: periods, selectedID: $selectedPeriodID, allowsPlanning: true)
                }

                if let period {
                    periodSection(for: period)
                    moneySection(for: period)
                    insightsSection(for: period)
                }
            }
            .navigationTitle("Plan")
        }
    }

    // MARK: - Sections

    /// The plan for a period, as steps: what comes in, what goes out for sure, what you want to spend.
    private func periodSection(for period: BudgetPeriod) -> some View {
        let incomeCount = (period.incomes ?? []).count
        let plannedCount = plannedPayments.filter { period.contains($0.date) }.count
        let leftToSpend = period.availableToSpend
        let notBudgeted = leftToSpend - period.totalBudgets

        return Section {
            NavigationLink {
                PeriodIncomeView(period: period)
            } label: {
                step(1, "Income", countText(incomeCount, "item", "items"), period.totalIncome, sign: "+ ")
            }
            NavigationLink {
                PeriodFixedCostsView(period: period)
            } label: {
                step(2, "Fixed costs", fixedSubtitle(for: period), period.totalFixedCosts, sign: "− ")
            }
            NavigationLink {
                PlannedPaymentsView(period: period)
            } label: {
                step(3, "Planned payments", countText(plannedCount, "payment", "payments"), period.totalPlanned, sign: "− ")
            }
            AmountRow(title: "Left to spend", amount: leftToSpend,
                      color: leftToSpend < 0 ? Color.red : Color.primary)
                .fontWeight(.semibold)
            NavigationLink {
                PeriodBudgetsView(period: period)
            } label: {
                step(4, "Budgets", "\(categories.count) categories", period.totalBudgets, sign: "− ")
            }
            AmountRow(title: notBudgeted >= 0 ? "Not budgeted" : "Budgeted too much", amount: abs(notBudgeted),
                      color: notBudgeted < 0 ? Color.red : Color.primary)
                .fontWeight(.semibold)
        } header: {
            Text(period.isUpcoming ? "Plan for the next period" : "Plan for this period")
        }
    }

    private func step(_ number: Int, _ title: String, _ subtitle: String, _ amount: Decimal, sign: String) -> some View {
        HStack(spacing: 12) {
            Text("\(number)")
                .font(.footnote.weight(.bold))
                .foregroundStyle(.white)
                .frame(width: 22, height: 22)
                .background(Color.accentColor, in: Circle())
            AmountRow(title: title, subtitle: subtitle, amount: amount, sign: sign)
        }
    }

    private func moneySection(for period: BudgetPeriod) -> some View {
        Section {
            NavigationLink {
                CashWalletView()
            } label: {
                if cashCountedAt == 0 {
                    Label("Cash: count it once to start", systemImage: "banknote")
                } else {
                    AmountRow(title: "Cash", amount: CashWallet.balance(expenses: expenses, withdrawals: withdrawals, planned: plannedPayments))
                }
            }
            NavigationLink {
                MoneyNowView()
            } label: {
                Label("Money now (bank and cash)", systemImage: "building.columns")
            }
            NavigationLink {
                GoalsView()
            } label: {
                LabeledContent("Savings goals", value: goals.isEmpty ? "None" : "\(goals.count)")
            }
        } header: {
            Text("Your money")
        }
    }

    private func insightsSection(for period: BudgetPeriod) -> some View {
        Section {
            NavigationLink {
                SpendingHistoryView()
            } label: {
                Label("Spending per category", systemImage: "chart.bar.doc.horizontal")
            }
            NavigationLink {
                CategoryBreakdownView(period: period)
            } label: {
                Label("Fixed and variable per category", systemImage: "chart.bar.xaxis")
            }
            NavigationLink {
                TrendsView()
            } label: {
                Label("Trends", systemImage: "chart.bar")
            }
            NavigationLink {
                HistoryView()
            } label: {
                Label("All periods", systemImage: "clock.arrow.circlepath")
            }
        } header: {
            Text("Insights")
        }
    }

    // MARK: - Texts

    private func countText(_ count: Int, _ singular: String, _ plural: String) -> String {
        count == 1 ? "1 " + singular : "\(count) " + plural
    }

    private func fixedSubtitle(for period: BudgetPeriod) -> String {
        let costs = period.fixedCosts ?? []
        let linked = costs.filter { cost in
            guard !cost.templateKey.isEmpty,
                  let template = templates.first(where: { $0.key == cost.templateKey }) else { return false }
            return !template.bankKeyList.isEmpty
        }.count
        let base = countText(costs.count, "item", "items")
        guard hasBank, !costs.isEmpty else { return base }
        return base + " · \(linked) recognised at your bank"
    }
}

// MARK: - Budgets of one period

/// The budgets of one period. Tap a category to change its budget (the category editor, for this
/// period). Every new period starts with the budgets of the period before it.
struct PeriodBudgetsView: View {
    let period: BudgetPeriod

    @Environment(\.modelContext) private var context
    @Query(sort: \BudgetCategory.sortOrder) private var categories: [BudgetCategory]
    @Query(sort: \BudgetPeriod.startDate) private var periods: [BudgetPeriod]
    @Query private var expenses: [Expense]
    @State private var editing: BudgetCategory?
    @State private var adding = false
    @State private var confirmingCopy = false

    private var previous: BudgetPeriod? {
        periods.last { $0.startDate < period.startDate }
    }

    var body: some View {
        List {
            Section {
                ForEach(categories) { category in
                    let budget = period.budget(for: category)
                    let spent = PeriodManager.spent(in: period, category: category, expenses: expenses)
                    Button {
                        editing = category
                    } label: {
                        HStack(spacing: 12) {
                            CategoryIcon(category: category)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(category.name).foregroundStyle(.primary)
                                if spent > 0 {
                                    Text("Spent " + spent.asCurrency)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            Text(budget > 0 ? budget.asCurrency : "No budget")
                                .monospacedDigit()
                                .foregroundStyle(budget > 0 ? Color.primary : Color.secondary)
                            Image(systemName: "pencil")
                                .foregroundStyle(.secondary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                Button {
                    adding = true
                } label: {
                    Label("Add category", systemImage: "plus")
                }
            } header: {
                Text(AppFormat.periodTitle(start: period.startDate, lastDay: period.lastDay))
            }

            Section {
                AmountRow(title: "Total budgets", amount: period.totalBudgets)
                    .fontWeight(.semibold)
            }

            Section {
                NavigationLink {
                    SuggestBudgetsView(period: period)
                } label: {
                    Label("Suggest budgets from your spending", systemImage: "wand.and.stars")
                }
                if previous != nil {
                    Button {
                        confirmingCopy = true
                    } label: {
                        Label("Same budgets as the period before", systemImage: "arrow.uturn.backward")
                    }
                }
                NavigationLink {
                    CategoriesSettingsView()
                } label: {
                    Label("Reorder or delete categories", systemImage: "arrow.up.arrow.down")
                }
            }
        }
        .navigationTitle("Budgets")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $editing) { category in
            CategoryEditSheet(category: category, period: period, focusBudget: true)
        }
        .sheet(isPresented: $adding) {
            CategoryEditSheet(category: nil, period: period)
        }
        .confirmationDialog("Use the budgets of the period before?", isPresented: $confirmingCopy,
                            titleVisibility: .visible) {
            Button("Use them") {
                if let previous {
                    PeriodManager.copyBudgets(into: period, from: previous, context: context)
                    context.saveOrReport()
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Every budget in this period becomes the same as in the period before it.")
        }
    }
}
