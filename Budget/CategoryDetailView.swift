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

    /// The category editor, opened at the top or at the budget.
    private enum Editor: String, Identifiable {
        case category, budget
        var id: String { rawValue }
    }

    var body: some View {
        let id = category.persistentModelID
        let items = expenses.filter {
            $0.category?.persistentModelID == id && period.contains($0.date)
        }
        let spent = items.reduce(Decimal(0)) { $0 + $1.money }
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
                Button {
                    editor = .category
                } label: {
                    HStack(spacing: 12) {
                        CategoryIcon(category: category, size: 44)
                        VStack(alignment: .leading) {
                            Text("Spent").font(.caption).foregroundStyle(.secondary)
                            Text(spent.asCurrency)
                                .font(.title2.weight(.bold))
                                .monospacedDigit()
                                .foregroundStyle(.primary)
                        }
                        Spacer()
                        Image(systemName: "pencil")
                            .foregroundStyle(.secondary)
                            .accessibilityLabel("Edit category")
                    }
                }
                .buttonStyle(.plain)

                budgetCard(spent: spent, budget: budget, suggestion: suggestion)
            } header: {
                Text(AppFormat.periodTitle(start: period.startDate, lastDay: period.lastDay))
            }

            if toCheck > 0 {
                Section {
                    NavigationLink {
                        CheckPaymentsView(category: category)
                    } label: {
                        Label(toCheck == 1 ? "1 payment to check" : "\(toCheck) payments to check",
                              systemImage: "checklist")
                            .foregroundStyle(.orange)
                    }
                } footer: {
                    Text("Payments from your bank's history that might be \(category.name). They count once you check them.")
                }
            }

            CategoryHistorySection(category: category, rows: rows, budget: budget,
                                   isComplete: { data.isComplete($0) })

            if !fixedItems.isEmpty {
                Section {
                    ForEach(fixedItems) { cost in
                        AmountRow(title: cost.name, subtitle: cost.detail, amount: cost.money)
                    }
                } header: {
                    Text("Fixed costs")
                } footer: {
                    Text("Fixed \(fixedTotal.asCurrency) + variable \(spent.asCurrency) = \((fixedTotal + spent).asCurrency) in total.")
                }
            }

            Section {
                if items.isEmpty {
                    Text("No expenses in this period")
                        .foregroundStyle(.secondary)
                }
                ForEach(items) { expense in
                    Button {
                        editing = expense
                    } label: {
                        ExpenseRow(expense: expense, showDate: true)
                    }
                    .buttonStyle(.plain)
                }
                .onDelete { offsets in
                    for index in offsets {
                        context.delete(items[index])
                    }
                }
            } header: {
                Text("Your expenses")
            }
        }
        .navigationTitle(category.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Edit") { editor = .category }
            }
        }
        .sheet(item: $editor) { mode in
            CategoryEditSheet(category: category, period: period, focusBudget: mode == .budget)
        }
        .sheet(item: $editing) { expense in
            ExpenseFormView(expense: expense)
        }
    }

    /// Spent against the budget, with a pencil on the budget, and the suggestion if it differs.
    @ViewBuilder
    private func budgetCard(spent: Decimal, budget: Decimal, suggestion: SpendingAnalysis.Suggestion?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if budget > 0 {
                ProgressView(value: min(max(spent, 0), budget).double, total: budget.double)
                    .tint(spent > budget ? .red : category.color)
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

            if let suggestion, suggestion.amount != budget {
                HStack {
                    Label("Suggested: \(suggestion.amount.asCurrency)", systemImage: "wand.and.stars")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Use") {
                        PeriodManager.setBudget(suggestion.amount, for: category, in: period, context: context)
                        for later in periods where later.startDate > period.startDate {
                            PeriodManager.setBudget(suggestion.amount, for: category, in: later, context: context)
                        }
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
