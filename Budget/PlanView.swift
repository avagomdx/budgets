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
                    budgetsSection(for: period)
                    moneySection(for: period)
                    insightsSection(for: period)
                }
            }
            .navigationTitle("Plan")
        }
    }

    // MARK: - Sections

    private func periodSection(for period: BudgetPeriod) -> some View {
        let carriedNow = PeriodManager.carriedOver(into: period, expenses: expenses)
        let carried = period.isUpcoming
            ? PeriodManager.expectedCarryOver(into: period, expenses: expenses)
            : carriedNow
        let available = carried + period.availableToSpend
        let incomeCount = (period.incomes ?? []).count
        let plannedCount = plannedPayments.filter { period.contains($0.date) }.count

        return Section {
            if period.isUpcoming {
                AmountRow(title: "From this period", subtitle: "If you use your budgets before payday",
                          amount: carried)
            } else if abs(carried) >= 0.01 {
                AmountRow(title: "From last period", amount: carried)
            }
            NavigationLink {
                PeriodIncomeView(period: period)
            } label: {
                AmountRow(title: "Income", subtitle: countText(incomeCount, "item", "items"),
                          amount: period.totalIncome, sign: "+ ")
            }
            NavigationLink {
                PeriodFixedCostsView(period: period)
            } label: {
                AmountRow(title: "Fixed costs & savings", subtitle: fixedSubtitle(for: period),
                          amount: period.totalFixedCosts, sign: "− ")
            }
            NavigationLink {
                PlannedPaymentsView(period: period)
            } label: {
                AmountRow(title: "Planned payments", subtitle: countText(plannedCount, "payment", "payments"),
                          amount: period.totalPlanned, sign: "− ")
            }
            AmountRow(title: "Available to spend", amount: available,
                      color: available < 0 ? Color.red : Color.primary)
                .fontWeight(.semibold)
            if period.isUpcoming {
                AmountRow(title: "If you spend nothing more before payday",
                          amount: available - carried + carriedNow)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text(period.isUpcoming ? "Next period" : "This period")
        } footer: {
            Text("When you change income or a fixed cost, you choose: only this period, or from now on.")
        }
    }

    private func budgetsSection(for period: BudgetPeriod) -> some View {
        let budgeted = categories.reduce(0) { $0 + $1.budget }
        return Section {
            NavigationLink {
                CategoriesSettingsView()
            } label: {
                LabeledContent("Categories & budgets", value: budgeted.asCurrency)
            }
            NavigationLink {
                CategoryBreakdownView(period: period)
            } label: {
                Label("Fixed and variable per category", systemImage: "chart.bar.xaxis")
            }
        } header: {
            Text("Budgets")
        } footer: {
            Text("Budgets are the same every period.")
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
                    AmountRow(title: "Cash", amount: CashWallet.balance(expenses: expenses, withdrawals: withdrawals))
                }
            }
            if period.isCurrent {
                NavigationLink {
                    CashCheckView(period: period)
                } label: {
                    Label("Check your money", systemImage: "checkmark.seal")
                }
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
                TrendsView()
            } label: {
                Label("Trends", systemImage: "chart.bar")
            }
            if hasBank {
                NavigationLink {
                    FixedCostCheckView()
                } label: {
                    Label("Check fixed costs with your bank", systemImage: "checklist")
                }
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
