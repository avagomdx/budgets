import SwiftData
import SwiftUI

// MARK: - What's left moves on (per category)

/// For categories that keep what's left: last period's rest is added to this period's budget
/// (or taken off, if you spent more).
@MainActor
enum BudgetCarry {
    /// Works out what every period got from the one before it. Payments can still change in earlier
    /// periods, so it's done again every time.
    static func refresh(context: ModelContext, now: Date = .now) {
        let categories = (try? context.fetch(FetchDescriptor<BudgetCategory>())) ?? []
        let periods = (try? context.fetch(FetchDescriptor<BudgetPeriod>(sortBy: [SortDescriptor(\.startDate)]))) ?? []
        let keeping = categories.filter { $0.carryOver && $0.carrySince != nil }
        let expenses = keeping.isEmpty ? [] : (try? context.fetch(FetchDescriptor<Expense>())) ?? []
        var changed = false
        for category in categories {
            let since = keeping.contains { $0 === category } ? category.carrySince : nil
            var rest: Decimal = 0
            for period in periods {
                // Only for periods that started: before that, nothing is left over yet.
                let hasStarted = period.startDate <= now
                let carried = since.map { period.startDate > $0 } == true && hasStarted ? rest : 0
                let item = period.budgetItem(for: category)
                if let item, item.carriedMoney != carried {
                    item.carriedMoney = carried
                    changed = true
                } else if item == nil, carried != 0 {
                    let new = PeriodBudget(amount: 0)
                    context.insert(new)
                    new.period = period
                    new.category = category
                    new.carriedMoney = carried
                    changed = true
                }
                guard let since, period.startDate >= since, hasStarted else { continue }
                let total = (item?.money ?? 0) + (item?.movedMoney ?? 0) + carried
                rest = total - PeriodManager.spent(in: period, category: category, expenses: expenses)
            }
        }
        if changed { context.saveOrReport() }
    }

    /// Turns it on or off. It starts with what's left at the end of the current period.
    static func set(_ isOn: Bool, for category: BudgetCategory, context: ModelContext) {
        guard category.carryOver != isOn || (isOn && category.carrySince == nil) else { return }
        category.carryOver = isOn
        if isOn {
            let periods = (try? context.fetch(FetchDescriptor<BudgetPeriod>(sortBy: [SortDescriptor(\.startDate)]))) ?? []
            category.carrySince = periods.last(where: \.isCurrent)?.startDate ?? .now
        } else {
            category.carrySince = nil
        }
        refresh(context: context)
    }
}

extension PeriodManager {
    /// Moves money from one budget to another, in this period only. Without `source` it's money
    /// that had no budget yet.
    static func moveBudget(_ amount: Decimal, from source: BudgetCategory?, to target: BudgetCategory,
                           in period: BudgetPeriod, context: ModelContext) {
        func change(_ category: BudgetCategory, by difference: Decimal) {
            if let item = period.budgetItem(for: category) {
                item.movedMoney += difference
            } else {
                let item = PeriodBudget(amount: 0)
                context.insert(item)
                item.period = period
                item.category = category
                item.movedMoney = difference
            }
        }
        if let source { change(source, by: -amount) }
        change(target, by: amount)
        context.saveOrReport()
    }
}

// MARK: - Moving money between budgets

/// Covers a budget that's short from another one that has money left.
struct MoveBudgetView: View {
    let category: BudgetCategory
    let period: BudgetPeriod

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Query(sort: \BudgetCategory.sortOrder) private var categories: [BudgetCategory]
    @Query private var expenses: [Expense]
    @State private var amountText: String
    @State private var source: Source?

    private enum Source: Hashable {
        case unbudgeted
        case category(PersistentIdentifier)
    }

    init(category: BudgetCategory, period: BudgetPeriod, amount: Decimal) {
        self.category = category
        self.period = period
        _amountText = State(initialValue: amount.editableAmountOrEmpty)
    }

    private struct Option: Identifiable {
        let id: Source
        let category: BudgetCategory?
        let left: Decimal
    }

    /// Everything with money left, most first.
    private var options: [Option] {
        var found = categories.filter { $0.persistentModelID != category.persistentModelID }.compactMap { item -> Option? in
            let left = period.budget(for: item) - PeriodManager.spent(in: period, category: item, expenses: expenses)
            return left > 0 ? Option(id: .category(item.persistentModelID), category: item, left: left) : nil
        }
        .sorted { $0.left > $1.left }
        let free = PeriodManager.carriedOver(into: period, expenses: expenses) + period.availableToSpend - period.totalBudgets
        if free > 0 {
            found.insert(Option(id: .unbudgeted, category: nil, left: free), at: 0)
        }
        return found
    }

    var body: some View {
        let options = options
        let amount = amountText.parsedAmount
        let chosen = options.first { $0.id == source }
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 12) {
                        CategoryIcon(category: category)
                        Text(category.name)
                        Spacer()
                        AmountField(placeholder: "0.00", text: $amountText)
                            .frame(maxWidth: 130)
                    }
                } header: {
                    Text("Add to")
                } footer: {
                    Text("Only for this period. Your usual budgets stay the same.")
                }

                Section {
                    if options.isEmpty {
                        Text("None of your other budgets has money left.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(options) { option in
                        Button {
                            source = option.id
                            Haptics.selection()
                        } label: {
                            row(option, amount: amount, isChosen: option.id == source)
                        }
                        .buttonStyle(.plain)
                    }
                } header: {
                    Text("Take it from")
                } footer: {
                    if let chosen, let amount, amount > chosen.left {
                        Text("That's more than what's left there.")
                            .foregroundStyle(.orange)
                    }
                }
            }
            .navigationTitle("Move budget")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Move") {
                        if let chosen, let amount { move(amount, from: chosen.category) }
                    }
                    .fontWeight(.semibold)
                    .disabled(chosen == nil || amount == nil)
                }
            }
            .onAppear {
                if source == nil { source = options.first { $0.left >= (amount ?? 0) }?.id ?? options.first?.id }
            }
        }
    }

    private func row(_ option: Option, amount: Decimal?, isChosen: Bool) -> some View {
        HStack(spacing: 12) {
            if let item = option.category {
                CategoryIcon(category: item)
            } else {
                CategoryIcon(icon: "tray", color: .gray)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(option.category?.name ?? L("Money without a budget"))
                Text(isChosen && amount != nil
                     ? L("\(option.left.asCurrency) left → \((option.left - (amount ?? 0)).asCurrency)")
                     : option.left.asCurrency + L(" left"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            Spacer()
            Image(systemName: isChosen ? "checkmark.circle.fill" : "circle")
                .font(.title3)
                .foregroundStyle(isChosen ? Color.accentColor : Color.secondary.opacity(0.4))
        }
        .contentShape(Rectangle())
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }

    private func move(_ amount: Decimal, from item: BudgetCategory?) {
        PeriodManager.moveBudget(amount, from: item, to: category, in: period, context: context)
        dismiss()
        Haptics.success()
        let (target, period, context) = (category, period, context)
        Toast.shared.show(L("\(amount.asCurrency) to \(target.name)"), icon: target.icon, color: target.color, actionTitle: L("Undo")) {
            PeriodManager.moveBudget(-amount, from: item, to: target, in: period, context: context)
        }
    }
}

// MARK: - Subcategories

/// Names inside a category ("Supermarket" and "Eating out" in Food). They only show where the money
/// went; the budget stays with the category.
@MainActor
enum Subcategories {
    /// The subcategory last given to each shop, for new payments.
    static func remembered(_ expenses: [Expense]) -> [String: String] {
        var found: [String: String] = [:]
        for expense in expenses.sorted(by: { $0.date < $1.date }) where expense.source == "bank" && !expense.subName.isEmpty {
            found[MerchantKey.make(expense.note)] = expense.subName
        }
        found[""] = nil
        return found
    }

    /// Gives a payment its subcategory, and the shop's other payments that have none yet too.
    static func set(_ name: String, for expense: Expense, context: ModelContext) {
        guard expense.subName != name else { return }
        expense.subName = name
        let key = MerchantKey.make(expense.note)
        guard expense.source == "bank", !name.isEmpty, !key.isEmpty, let category = expense.category else { return }
        for other in (try? context.fetch(FetchDescriptor<Expense>())) ?? []
        where other.source == "bank" && other.shownSub == nil && other.category === category
            && MerchantKey.make(other.note) == key {
            other.subName = name
        }
    }

    /// Spent per subcategory, biggest first; nil = without one.
    static func totals(_ expenses: [Expense], in category: BudgetCategory) -> [(name: String?, amount: Decimal)] {
        guard !category.subList.isEmpty else { return [] }
        var sums: [String: Decimal] = [:]
        for expense in expenses {
            guard let amount = expense.counted(in: category) else { continue }
            sums[expense.category === category ? expense.shownSub ?? "" : "", default: 0] += amount
        }
        return sums.map { ($0.key.isEmpty ? nil : $0.key, $0.value) }
            .sorted { $0.1 == $1.1 ? ($0.0 ?? "") < ($1.0 ?? "") : $0.1 > $1.1 }
    }
}

extension Expense {
    /// Its subcategory, if its category (still) has it.
    var shownSub: String? {
        guard !subName.isEmpty, let category, category.subList.contains(subName) else { return nil }
        return subName
    }
}

/// Add and remove subcategories in the category editor.
struct SubcategorySection: View {
    @Binding var names: [String]
    @State private var newName = ""

    var body: some View {
        Section {
            ForEach(names, id: \.self) { Text($0) }
                .onDelete { names.remove(atOffsets: $0) }
            HStack {
                TextField("e.g. Eating out", text: $newName)
                    .submitLabel(.done)
                    .onSubmit(add)
                Button("Add", action: add)
                    .buttonStyle(.bordered)
                    .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        } header: {
            Text("Subcategories")
        } footer: {
            Text("Optional. Shows where the money in this category goes. The budget stays for the whole category.")
        }
    }

    private func add() {
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        if !names.contains(where: { $0.localizedCaseInsensitiveCompare(name) == .orderedSame }) {
            withAnimation(.budgetChange) { names.append(name) }
        }
        newName = ""
    }
}

/// Keeps the budgets that carry over up to date while you change payments.
struct BudgetCarryWatcher: View {
    @Environment(\.modelContext) private var context
    @Query(filter: #Predicate<BudgetCategory> { $0.carryOver == true }) private var categories: [BudgetCategory]
    @Query private var expenses: [Expense]

    private var key: String {
        categories.map { category in
            let spent = expenses.reduce(Decimal(0)) { $0 + ($1.counted(in: category) ?? 0) }
            return category.name + "\(spent)"
        }
        .joined(separator: "|") + (categories.isEmpty ? "" : "|\(expenses.count)")
    }

    var body: some View {
        Color.clear.task(id: key) {
            if !categories.isEmpty { BudgetCarry.refresh(context: context) }
        }
    }
}
