import SwiftUI
import SwiftData

struct CategoryDetailView: View {
    let category: BudgetCategory
    let period: BudgetPeriod

    @Environment(\.modelContext) private var context
    @Query(sort: \Expense.date, order: .reverse) private var expenses: [Expense]
    @Query(sort: \BudgetPeriod.startDate) private var periods: [BudgetPeriod]
    @Query(sort: \BudgetCategory.sortOrder) private var categories: [BudgetCategory]
    @Query private var rules: [CategoryRule]
    @State private var history = SpendingHistory.shared
    @State private var editing: Expense?
    @State private var editor: Editor?
    @State private var deleting: Expense?
    @State private var editingCost: PeriodFixedCost?
    @State private var moving = false
    /// Only the payments of one subcategory ("" = those without one).
    @State private var shownSub: String?

    /// The category editor, opened at the top or at the budget.
    private enum Editor: Identifiable {
        case category, budget
        case suggestion(Decimal)
        var id: String {
            switch self {
            case .category: return "category"
            case .budget: return "budget"
            case .suggestion(let amount): return "suggestion-\(amount)"
            }
        }
    }

    var body: some View {
        let id = category.persistentModelID
        let items = expenses.filter {
            period.contains($0.date) && $0.counted(in: category) != nil
        }
        let shownItems = shownSub.map { sub in items.filter { ($0.category === category ? $0.shownSub ?? "" : "") == sub } } ?? items
        let spent = items.reduce(Decimal(0)) { $0 + ($1.counted(in: category) ?? 0) }
        let fixedItems = period.sortedFixedCosts.filter { $0.category?.persistentModelID == id }
        let fixedTotal = fixedItems.reduce(Decimal(0)) { $0 + $1.money }
        let budget = PeriodManager.effectiveBudget(category: category, period: period,
                                                   periods: periods, expenses: expenses)
        let _ = (history.version, rules.count)
        let data = SpendingAnalysis.Inputs(context: context, expenses: expenses, categories: categories, periods: periods)
        let ranges = SpendingAnalysis.ranges(periods: periods)
        let rows = ranges.map { range in
            CategoryHistorySection.Row(range: range,
                                       total: SpendingAnalysis.total(for: category, in: SpendingAnalysis.entries(in: range, data: data)))
        }
        let suggestion = SpendingAnalysis.suggestion(for: category, data: data, ranges: ranges)
        let toCheck = rows.reduce(0) { $0 + $1.total.toCheckCount }

        List {
            Section {
                HStack(spacing: 12) {
                    CategoryIcon(category: category, size: 44)
                    VStack(alignment: .leading) {
                        Text("Spent").font(.caption).foregroundStyle(.secondary)
                        Text(spent.asCurrency)
                            .font(.title2.weight(.bold))
                            .monospacedDigit()
                    }
                }

                budgetCard(spent: spent, budget: budget, suggestion: suggestion)
            } header: {
                Text(AppFormat.periodTitle(start: period.startDate, lastDay: period.lastDay))
            }

            if !category.subList.isEmpty, !items.isEmpty {
                subSection(items, spent: spent)
            }

            if toCheck > 0 {
                Section {
                    NavigationLink {
                        CheckPaymentsView(category: category)
                    } label: {
                        Label(toCheck == 1 ? "1 uncertain payment" : "\(toCheck) uncertain payments",
                              systemImage: "questionmark.circle")
                            .foregroundStyle(.orange)
                    }
                } footer: {
                    Text("Counted once you settle them.")
                }
            }

            CategoryHistorySection(category: category, rows: rows, budget: budget,
                                   isComplete: { data.isComplete($0) })

            if !fixedItems.isEmpty {
                Section {
                    ForEach(fixedItems) { cost in
                        Button {
                            editingCost = cost
                        } label: {
                            AmountRow(title: cost.name, subtitle: cost.detail.localizedText, amount: cost.money)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                } header: {
                    Text("Fixed costs")
                } footer: {
                    Text("Fixed \(fixedTotal.asCurrency) + variable \(spent.asCurrency) = \((fixedTotal + spent).asCurrency) in total.")
                }
            }

            Section {
                if shownItems.isEmpty {
                    Text("No expenses in this period")
                        .foregroundStyle(.secondary)
                }
                ForEach(shownItems) { expense in
                    Button {
                        editing = expense
                    } label: {
                        ExpenseRow(expense: expense, showDate: true, category: category)
                    }
                    .buttonStyle(.plain)
                }
                .onDelete { offsets in
                    deleting = offsets.first.map { shownItems[$0] }
                }
            } header: {
                Text(shownSub.map { L("Payments · ") + ($0.isEmpty ? L("No subcategory") : $0) } ?? L("Payments"))
            }
        }
        .navigationTitle(category.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Edit") { editor = .category }
            }
        }
        .deletePaymentDialog($deleting)
        .sheet(isPresented: $moving) {
            MoveBudgetView(category: category, period: period, amount: max(0, spent - budget))
        }
        .sheet(item: $editingCost) { cost in
            FixedCostEditView(period: period, target: .edit(cost))
        }
        .sheet(item: $editor) { mode in
            switch mode {
            case .category:
                CategoryEditSheet(category: category, period: period, allowsDelete: false)
            case .budget:
                CategoryEditSheet(category: category, period: period, focusBudget: true, allowsDelete: false)
            case .suggestion(let amount):
                CategoryEditSheet(category: category, period: period, focusBudget: true, budget: amount,
                                  allowsDelete: false)
            }
        }
        .sheet(item: $editing) { expense in
            ExpenseFormView(expense: expense)
        }
    }

    private func subSection(_ items: [Expense], spent: Decimal) -> some View {
        Section {
            ForEach(Subcategories.totals(items, in: category), id: \.name) { total in
                let id = total.name ?? ""
                Button {
                    withAnimation(.budgetChange) { shownSub = shownSub == id ? nil : id }
                    Haptics.selection()
                } label: {
                    VStack(spacing: 6) {
                        HStack {
                            Text(total.name ?? L("No subcategory"))
                                .fontWeight(shownSub == id ? .semibold : .regular)
                            Spacer()
                            AmountText(amount: total.amount)
                            if shownSub == id {
                                Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
                            }
                        }
                        FillBar(fraction: total.amount.fraction(of: spent),
                                color: total.name == nil ? .gray : category.color, height: 5)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        } header: {
            Text("Subcategories")
        } footer: {
            Text("Tap one to see only its payments. Open a payment to give it a subcategory.")
        }
    }

    /// What changed this period's budget, besides your usual one.
    private var budgetNote: String? {
        guard let item = period.budgetItem(for: category), item.movedMoney != 0 || item.carriedMoney != 0 else { return nil }
        var parts = [item.money.asCurrency + L(" usually")]
        if item.carriedMoney != 0 {
            parts.append((item.carriedMoney > 0 ? "+ " : "− ") + abs(item.carriedMoney).asCurrency + L(" from last period"))
        }
        if item.movedMoney != 0 {
            parts.append((item.movedMoney > 0 ? "+ " : "− ") + abs(item.movedMoney).asCurrency + L(" moved"))
        }
        return parts.joined(separator: ", ")
    }

    /// Spent against the budget, with a pencil on the budget, and the suggestion if it differs.
    @ViewBuilder
    private func budgetCard(spent: Decimal, budget: Decimal, suggestion: SpendingAnalysis.Suggestion?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if budget > 0 {
                FillBar(fraction: spent.fraction(of: budget), color: spent > budget ? .red : category.color, height: 10,
                        marker: period.isCurrent ? Insights.elapsedFraction(of: period) : nil)
            }
            HStack {
                if budget > 0 {
                    Text(spent > budget ? "\((spent - budget).asCurrency) over" : "\((budget - spent).asCurrency) left")
                        .foregroundStyle(spent > budget ? Color.red : Color.secondary)
                }
                Spacer()
                Button {
                    editor = .budget
                } label: {
                    HStack(spacing: 4) {
                        Text(budget > 0 ? "of \(budget.asCurrency)" : "Set a budget")
                        Image(systemName: "pencil")
                    }
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(budget > 0 ? "Budget \(budget.asCurrency), change" : "Set a budget")
            }
            .font(.caption)
            .monospacedDigit()

            if let budgetNote {
                Text(budgetNote)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }

            if !period.isUpcoming, period.endDate > .now, budget > 0 || spent > 0 {
                Button {
                    moving = true
                } label: {
                    Label(budget > 0 && spent > budget ? "Cover it from another budget" : "Move budget here",
                          systemImage: "arrow.left.arrow.right")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .tint(spent > budget && budget > 0 ? .red : .accentColor)
                .padding(.top, 4)
            }

            if let suggestion, suggestion.amount != period.baseBudget(for: category) {
                HStack {
                    Label("Suggested: \(suggestion.amount.asCurrency)", systemImage: "wand.and.stars")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Use") {
                        editor = .suggestion(suggestion.amount)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                .font(.caption)
                .padding(.top, 4)
            } else if suggestion == nil {
                Label("A suggested budget appears after two full periods of payments.", systemImage: "wand.and.stars")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.top, 4)
            }
        }
    }
}
