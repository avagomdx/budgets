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
        let incomeCount = (period.incomes ?? []).count
        let plannedCount = plannedPayments.filter { period.contains($0.date) }.count
        let net = period.availableToSpend

        return Section {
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
            AmountRow(title: "Income minus all of this", amount: net,
                      color: net < 0 ? Color.red : Color.primary)
                .fontWeight(.semibold)
        } header: {
            Text(period.isUpcoming ? "Next period" : "This period")
        } footer: {
            Text("When you change income or a fixed cost, you choose: only this period, or from now on. Whether you'll make it, with your real money, is on Home.")
        }
    }

    private func budgetsSection(for period: BudgetPeriod) -> some View {
        Section {
            NavigationLink {
                PeriodBudgetsView(period: period)
            } label: {
                LabeledContent("Budgets this period", value: period.totalBudgets.asCurrency)
            }
            NavigationLink {
                CategoryBreakdownView(period: period)
            } label: {
                Label("Fixed and variable per category", systemImage: "chart.bar.xaxis")
            }
        } header: {
            Text("Budgets")
        } footer: {
            Text("Each period has its own budgets. A new period starts with the budgets of the period before it.")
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

// MARK: - Budgets of one period

/// The budgets of one period. Every new period starts with the budgets of the period before it.
struct PeriodBudgetsView: View {
    let period: BudgetPeriod

    @Environment(\.modelContext) private var context
    @Query(sort: \BudgetCategory.sortOrder) private var categories: [BudgetCategory]
    @Query(sort: \BudgetPeriod.startDate) private var periods: [BudgetPeriod]
    @Query private var expenses: [Expense]
    @State private var refresh = 0
    @State private var message: String?

    private var previous: BudgetPeriod? {
        periods.last { $0.startDate < period.startDate }
    }

    private var later: [BudgetPeriod] {
        periods.filter { $0.startDate > period.startDate }
    }

    var body: some View {
        List {
            Section {
                ForEach(categories) { category in
                    PeriodBudgetRow(period: period, category: category,
                                    spent: PeriodManager.spent(in: period, category: category, expenses: expenses))
                        .id("\(category.persistentModelID.hashValue)-\(refresh)")
                }
            } header: {
                Text(AppFormat.periodTitle(start: period.startDate, lastDay: period.lastDay))
            } footer: {
                Text("Only for this period. A new period starts with the budgets of the period before it. Leave a budget empty for no budget.")
            }

            Section {
                AmountRow(title: "Total", amount: period.totalBudgets)
                    .fontWeight(.semibold)
            }

            Section {
                NavigationLink {
                    SuggestBudgetsView(period: period)
                } label: {
                    Label("Suggest budgets from your spending", systemImage: "wand.and.stars")
                }
                NavigationLink {
                    CheckPaymentsView()
                } label: {
                    Label("Check uncertain payments", systemImage: "checklist")
                }
            } footer: {
                Text("Suggestions are based on what you spent in your last full periods, also before you used Budget (from your bank's history).")
            }

            Section {
                if previous != nil {
                    Button {
                        if let previous {
                            PeriodManager.copyBudgets(into: period, from: previous, context: context)
                            context.saveOrReport()
                            refresh += 1
                            message = "This period now has the same budgets as the period before it."
                        }
                    } label: {
                        Label("Same as the period before", systemImage: "arrow.uturn.backward")
                    }
                }
                if !later.isEmpty {
                    Button {
                        for item in later {
                            PeriodManager.copyBudgets(into: item, from: period, context: context)
                        }
                        context.saveOrReport()
                        message = later.count == 1
                            ? "The next period now has these budgets too."
                            : "The \(later.count) later periods now have these budgets too."
                    } label: {
                        Label("Use these in later periods too", systemImage: "arrow.right.to.line")
                    }
                }
                NavigationLink {
                    CategoriesSettingsView()
                } label: {
                    Label("Add or change categories", systemImage: "tag")
                }
            }
        }
        .navigationTitle("Budgets")
        .navigationBarTitleDisplayMode(.inline)
        .alert("Budgets", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK", role: .cancel) { message = nil }
        } message: {
            Text(message ?? "")
        }
    }
}

private struct PeriodBudgetRow: View {
    let period: BudgetPeriod
    let category: BudgetCategory
    let spent: Decimal

    @Environment(\.modelContext) private var context
    @State private var text: String

    init(period: BudgetPeriod, category: BudgetCategory, spent: Decimal) {
        self.period = period
        self.category = category
        self.spent = spent
        let budget = period.budget(for: category)
        _text = State(initialValue: budget > 0 ? budget.editableAmount : "")
    }

    var body: some View {
        HStack(spacing: 12) {
            CategoryIcon(category: category)
            VStack(alignment: .leading, spacing: 2) {
                Text(category.name)
                if spent > 0 {
                    Text("Spent " + spent.asCurrency)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            AmountField(placeholder: "None", text: $text)
                .frame(maxWidth: 130)
        }
        .onChange(of: text) { _, newValue in
            let trimmed = newValue.trimmingCharacters(in: .whitespaces)
            let value: Decimal? = trimmed.isEmpty ? 0 : trimmed.amountValue
            if let value {
                PeriodManager.setBudget(value, for: category, in: period, context: context)
            }
        }
    }
}
