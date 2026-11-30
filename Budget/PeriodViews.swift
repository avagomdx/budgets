import SwiftUI
import SwiftData

// MARK: - Edit targets

enum IncomeEditTarget: Identifiable {
    case edit(IncomeEntry)
    case add(extra: Bool)

    var id: String {
        switch self {
        case .edit(let entry): return "edit-\(entry.persistentModelID.hashValue)"
        case .add(let extra): return extra ? "add-extra" : "add-regular"
        }
    }
}

enum FixedCostEditTarget: Identifiable {
    case edit(PeriodFixedCost)
    case add

    var id: String {
        switch self {
        case .edit(let cost): return "edit-\(cost.persistentModelID.hashValue)"
        case .add: return "add"
        }
    }
}

// MARK: - Sections (used on the period screens and in the check-in)

struct PeriodIncomeSections: View {
    let period: BudgetPeriod
    var showsExtra = true
    let onSelect: (IncomeEditTarget) -> Void

    var body: some View {
        let entries = period.sortedIncomes
        let regular = entries.filter { !$0.isExtra }
        let extra = entries.filter { $0.isExtra }

        Section {
            ForEach(regular) { entry in
                Button {
                    onSelect(.edit(entry))
                } label: {
                    AmountRow(title: entry.name, amount: entry.amount)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Button {
                onSelect(.add(extra: false))
            } label: {
                Label("Add income", systemImage: "plus")
            }
        } header: {
            Text("Income")
        } footer: {
            Text("Total income: \(period.totalIncome.asCurrency)")
        }

        if showsExtra {
            Section {
                ForEach(extra) { entry in
                    Button {
                        onSelect(.edit(entry))
                    } label: {
                        AmountRow(title: entry.name, subtitle: entry.date.dayTitle, amount: entry.amount, sign: "+ ")
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                Button {
                    onSelect(.add(extra: true))
                } label: {
                    Label("Add extra income", systemImage: "plus")
                }
            } header: {
                Text("Extra income")
            } footer: {
                Text("Refunds, Tikkies and other money that comes in during the period. It's added to what you have left to spend.")
            }
        }
    }
}

struct PeriodFixedCostSections: View {
    let period: BudgetPeriod
    let onSelect: (FixedCostEditTarget) -> Void

    @Query private var templates: [FixedCostTemplate]
    @Query private var connections: [BankConnection]

    var body: some View {
        let costs = period.sortedFixedCosts
        let regular = costs.filter { !$0.isSavings }
        let savings = costs.filter { $0.isSavings }

        Section {
            ForEach(regular) { cost in
                row(for: cost)
            }
            Button {
                onSelect(.add)
            } label: {
                Label("Add a fixed cost", systemImage: "plus")
            }
        } header: {
            Text("Fixed costs")
        } footer: {
            Text("Tap a fixed cost to change it for this period only, or for every period from now on. \(Image(systemName: "building.columns")) = recognised at your bank.")
        }

        if !savings.isEmpty {
            Section {
                ForEach(savings) { cost in
                    row(for: cost)
                }
            } header: {
                Text("Savings")
            }
        }

        Section {
            AmountRow(title: "Total fixed costs", amount: period.totalFixedCosts)
                .fontWeight(.semibold)
        }
    }

    /// In the current period: whether it has gone out yet.
    private func subtitle(for cost: PeriodFixedCost) -> String {
        guard period.isCurrent else { return cost.detail }
        let hasBank = connections.contains { $0.isValid }
        let left = FixedCostStatus.stillToPay(cost, templates: templates, hasBank: hasBank)
        let status = left < 0.01 ? "paid" : "not paid yet"
        return cost.detail.isEmpty ? status.capitalizedFirst : cost.detail + " · " + status
    }

    private func isLinkedToBank(_ cost: PeriodFixedCost) -> Bool {
        guard !cost.templateKey.isEmpty,
              let template = templates.first(where: { $0.key == cost.templateKey }) else { return false }
        return !template.bankKeyList.isEmpty
    }

    private func row(for cost: PeriodFixedCost) -> some View {
        Button {
            onSelect(.edit(cost))
        } label: {
            HStack(spacing: 6) {
                if isLinkedToBank(cost) {
                    Image(systemName: "building.columns")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                AmountRow(title: cost.name, subtitle: subtitle(for: cost), amount: cost.amount)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Period screens

struct PeriodIncomeView: View {
    let period: BudgetPeriod
    @State private var target: IncomeEditTarget?
    @Query private var connections: [BankConnection]

    var body: some View {
        List {
            PeriodIncomeSections(period: period) { target = $0 }

            if connections.contains(where: { $0.isValid }) {
                Section {
                    NavigationLink {
                        IncomeImportView()
                    } label: {
                        Label("Find your income in your bank", systemImage: "building.columns")
                    }
                }
            }
        }
        .navigationTitle("Income")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $target) { target in
            IncomeEntryEditView(period: period, target: target)
        }
    }
}

struct PeriodFixedCostsView: View {
    @Environment(\.modelContext) private var context
    @Query private var connections: [BankConnection]
    let period: BudgetPeriod
    @State private var target: FixedCostEditTarget?
    @State private var resultMessage: String?

    var body: some View {
        List {
            if connections.contains(where: { $0.isValid }) {
                Section {
                    NavigationLink {
                        FixedCostImportView()
                    } label: {
                        Label("Find fixed costs in your bank", systemImage: "building.columns")
                    }
                } footer: {
                    Text("Looks for payments that come back every week, month, quarter or year. You can change their names and amounts before adding them.")
                }
            }

            PeriodFixedCostSections(period: period) { target = $0 }

            Section {
                Button {
                    let added = PeriodManager.addMissingDefaultFixedCosts(to: period, context: context)
                    resultMessage = added == 0
                        ? "All your default fixed costs are already in this period."
                        : "Added \(added) fixed \(added == 1 ? "cost" : "costs") from your defaults."
                } label: {
                    Label("Add missing defaults", systemImage: "square.and.arrow.down")
                }
            } footer: {
                Text("Adds default fixed costs that aren't in this period yet.")
            }
        }
        .alert("Fixed costs",
               isPresented: Binding(get: { resultMessage != nil },
                                    set: { if !$0 { resultMessage = nil } })) {
            Button("OK", role: .cancel) { resultMessage = nil }
        } message: {
            Text(resultMessage ?? "")
        }
        .navigationTitle("Fixed costs")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $target) { target in
            PeriodFixedCostEditView(period: period, target: target)
        }
    }
}

// MARK: - Edit sheets

/// "Only this period" or "this and later periods" (which also changes the default for new periods).
struct ChangeScopePicker: View {
    @Binding var fromNowOn: Bool
    let isNew: Bool

    private var footer: String {
        if isNew {
            return fromNowOn
                ? "Added to this period, the periods after it, and every new period."
                : "Only added to this period."
        }
        return fromNowOn
            ? "Changes this period, the periods after it, and every new period."
            : "Only this period changes. Other periods stay as they are."
    }

    var body: some View {
        Section {
            Picker("Apply to", selection: $fromNowOn) {
                Text("Only this period").tag(false)
                Text("From now on").tag(true)
            }
            .pickerStyle(.segmented)
        } footer: {
            Text(footer)
        }
    }
}

struct IncomeEntryEditView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Query private var sources: [IncomeSource]
    @Query(sort: \BudgetPeriod.startDate) private var periods: [BudgetPeriod]

    let period: BudgetPeriod
    private let entry: IncomeEntry?
    private let isExtra: Bool

    @State private var name: String
    @State private var amountText: String
    @State private var date: Date
    @State private var fromNowOn = false

    init(period: BudgetPeriod, target: IncomeEditTarget) {
        self.period = period
        switch target {
        case .edit(let entry):
            self.entry = entry
            self.isExtra = entry.isExtra
            _name = State(initialValue: entry.name)
            _amountText = State(initialValue: entry.amount.editableAmountOrEmpty)
            _date = State(initialValue: entry.date)
        case .add(let extra):
            self.entry = nil
            self.isExtra = extra
            _name = State(initialValue: "")
            _amountText = State(initialValue: "")
            _date = State(initialValue: period.isCurrent ? Date.now : period.startDate)
        }
    }

    private var linkedSource: IncomeSource? {
        guard let key = entry?.sourceKey, !key.isEmpty else { return nil }
        return sources.first { $0.key == key }
    }

    /// Regular income can apply to later periods: new income, or income that comes from a default.
    private var canApplyLater: Bool {
        !isExtra && (entry == nil || linkedSource != nil)
    }

    private var laterPeriods: [BudgetPeriod] {
        periods.filter { $0.startDate > period.startDate }
    }

    private var amount: Double? { amountText.parsedNonNegativeAmount }

    private var canSave: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && amount != nil
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(isExtra ? "e.g. Refund" : "e.g. Salary", text: $name)
                    AmountField(placeholder: "0.00", text: $amountText)
                    if isExtra {
                        DatePicker("Date", selection: $date, displayedComponents: .date)
                    }
                }

                if canApplyLater {
                    ChangeScopePicker(fromNowOn: $fromNowOn, isNew: entry == nil)
                }

                if entry != nil {
                    Section {
                        Button("Delete from this period", role: .destructive) {
                            if let entry {
                                context.delete(entry)
                                context.saveOrReport()
                            }
                            dismiss()
                        }
                    }
                }
            }
            .navigationTitle(isExtra ? "Extra income" : "Income")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .fontWeight(.semibold)
                        .disabled(!canSave)
                }
            }
        }
    }

    private func save() {
        guard let amount else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if let entry {
            entry.name = trimmed
            entry.amount = amount
            if isExtra { entry.date = date }
            if fromNowOn, let source = linkedSource {
                source.name = trimmed
                source.amount = amount
                for later in laterPeriods {
                    for copy in later.incomes ?? [] where copy.sourceKey == source.key {
                        copy.name = trimmed
                        copy.amount = amount
                    }
                }
            }
        } else {
            var sourceKey = ""
            if fromNowOn && !isExtra {
                let order = (sources.map(\.sortOrder).max() ?? -1) + 1
                let source = IncomeSource(name: trimmed, amount: amount, sortOrder: order)
                context.insert(source)
                sourceKey = source.key
                for later in laterPeriods {
                    let copy = IncomeEntry(name: trimmed, amount: amount, isExtra: false, date: later.startDate,
                                           sortOrder: order, sourceKey: source.key)
                    context.insert(copy)
                    copy.period = later
                }
            }
            let order = (period.incomes ?? []).map(\.sortOrder).max() ?? 0
            let newEntry = IncomeEntry(name: trimmed, amount: amount, isExtra: isExtra,
                                       date: isExtra ? date : period.startDate,
                                       sortOrder: order + 1, sourceKey: sourceKey)
            context.insert(newEntry)
            newEntry.period = period
        }
        context.saveOrReport()
        dismiss()
    }
}

struct PeriodFixedCostEditView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Query private var templates: [FixedCostTemplate]
    @Query(sort: \BudgetPeriod.startDate) private var periods: [BudgetPeriod]

    let period: BudgetPeriod
    private let cost: PeriodFixedCost?

    @State private var name: String
    @State private var amountText: String
    @State private var isSavings: Bool
    @State private var category: BudgetCategory?
    @State private var fromNowOn = false

    init(period: BudgetPeriod, target: FixedCostEditTarget) {
        self.period = period
        switch target {
        case .edit(let cost):
            self.cost = cost
            _name = State(initialValue: cost.name)
            _amountText = State(initialValue: cost.amount.editableAmountOrEmpty)
            _isSavings = State(initialValue: cost.isSavings)
            _category = State(initialValue: cost.category)
        case .add:
            self.cost = nil
            _name = State(initialValue: "")
            _amountText = State(initialValue: "")
            _isSavings = State(initialValue: false)
            _category = State(initialValue: nil)
        }
    }

    /// The default this cost was copied from.
    private var linkedTemplate: FixedCostTemplate? {
        guard let key = cost?.templateKey, !key.isEmpty else { return nil }
        return templates.first { $0.key == key }
    }

    /// New costs, and costs that come from a default, can apply to later periods.
    private var canApplyLater: Bool {
        cost == nil || linkedTemplate != nil
    }

    /// Weekly, quarterly and yearly amounts are calculated per period, so only the name etc. carry on.
    private var amountCarriesOn: Bool {
        linkedTemplate.map { $0.frequency == .monthly } ?? true
    }

    private var laterPeriods: [BudgetPeriod] {
        periods.filter { $0.startDate > period.startDate }
    }

    private var amount: Double? { amountText.parsedAmount }

    private var canSave: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && amount != nil
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $name)
                    AmountField(placeholder: "0.00", text: $amountText)
                    Toggle("This is savings", isOn: $isSavings)
                    CategoryPickerRow(selection: $category)
                } footer: {
                    if let detail = cost?.detail, !detail.isEmpty {
                        Text(detail)
                    }
                }

                if canApplyLater {
                    ChangeScopePicker(fromNowOn: $fromNowOn, isNew: cost == nil)
                    if fromNowOn && !amountCarriesOn {
                        Text("The amount of a weekly, quarterly or yearly cost is worked out per period, so only the name, savings and category change in other periods.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                if let template = linkedTemplate {
                    FixedCostBankSection(template: template)
                }

                if cost != nil {
                    Section {
                        Button("Remove from this period", role: .destructive) {
                            if let cost {
                                context.delete(cost)
                                context.saveOrReport()
                            }
                            dismiss()
                        }
                    }
                }
            }
            .navigationTitle(cost == nil ? "New fixed cost" : "Fixed cost")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .fontWeight(.semibold)
                        .disabled(!canSave)
                }
            }
        }
    }

    private func save() {
        guard let amount else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if let cost {
            cost.name = trimmed
            cost.amount = amount
            cost.isSavings = isSavings
            cost.category = category
            if fromNowOn, let template = linkedTemplate {
                template.rename(to: trimmed)
                template.isSavings = isSavings
                template.category = category
                if amountCarriesOn {
                    template.amount = amount
                }
                for later in laterPeriods {
                    for copy in later.fixedCosts ?? [] where copy.templateKey == template.key {
                        copy.name = trimmed
                        copy.isSavings = isSavings
                        copy.category = category
                        if amountCarriesOn {
                            copy.amount = amount
                        }
                    }
                }
                FixedCostMatcher.requestLearning()
            }
        } else {
            var templateKey = ""
            if fromNowOn {
                let order = (templates.map(\.sortOrder).max() ?? -1) + 1
                let template = FixedCostTemplate(name: trimmed, amount: amount, frequency: .monthly, mode: .whenDue,
                                                 anchorDate: period.startDate, isSavings: isSavings, sortOrder: order)
                context.insert(template)
                template.category = category
                templateKey = template.key
            }
            let order = (period.fixedCosts ?? []).map(\.sortOrder).max() ?? 0
            let newCost = PeriodFixedCost(name: trimmed, amount: amount, isSavings: isSavings,
                                          sortOrder: order + 1, templateKey: templateKey,
                                          detail: fromNowOn ? "Monthly" : "This period only")
            context.insert(newCost)
            newCost.period = period
            newCost.category = category
            if fromNowOn {
                context.saveOrReport()
                for later in laterPeriods {
                    PeriodManager.addMissingDefaultFixedCosts(to: later, context: context)
                }
            }
        }
        context.saveOrReport()
        dismiss()
    }
}

// MARK: - New-period check-in

struct CheckInView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \BudgetPeriod.startDate) private var periods: [BudgetPeriod]
    @Query private var expenses: [Expense]
    @Query(sort: \SavingsGoal.createdAt) private var goals: [SavingsGoal]
    @State private var movedToGoalName: String?

    let period: BudgetPeriod
    @State private var incomeTarget: IncomeEditTarget?
    @State private var costTarget: FixedCostEditTarget?

    /// Left over from earlier periods; added to this period automatically.
    private var previousLeftover: Double {
        PeriodManager.carriedOver(into: period, expenses: expenses)
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("It's payday!")
                            .font(.title2.bold())
                        Text(AppFormat.periodTitle(start: period.startDate, lastDay: period.lastDay))
                            .font(.headline)
                            .foregroundStyle(.secondary)
                        Text("Check your income and fixed costs for this period. Tap an item to change it.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                }

                PeriodIncomeSections(period: period, showsExtra: false) { incomeTarget = $0 }

                if abs(previousLeftover) >= 0.01 {
                    Section {
                        AmountRow(title: "From last period", amount: previousLeftover,
                                  color: previousLeftover < 0 ? Color.red : Color.primary)
                        if previousLeftover > 0 && !goals.isEmpty && movedToGoalName == nil {
                            Menu {
                                ForEach(goals) { goal in
                                    Button(goal.name) {
                                        moveLeftover(to: goal)
                                    }
                                }
                            } label: {
                                Label("Put it in a savings goal instead", systemImage: "star")
                            }
                        }
                        if let movedToGoalName {
                            Label("Moved to \(movedToGoalName)", systemImage: "checkmark.circle")
                                .foregroundStyle(.green)
                        }
                    } footer: {
                        Text(leftoverFooter)
                    }
                }

                PeriodFixedCostSections(period: period) { costTarget = $0 }

                Section {
                    AmountRow(title: "Left to spend this period",
                              amount: previousLeftover + period.availableToSpend)
                        .fontWeight(.semibold)
                }
            }
            .navigationTitle("New period")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Start period") {
                        period.isCheckedIn = true
                        context.saveOrReport()
                    }
                    .fontWeight(.semibold)
                }
            }
            .sheet(item: $incomeTarget) { target in
                IncomeEntryEditView(period: period, target: target)
            }
            .sheet(item: $costTarget) { target in
                PeriodFixedCostEditView(period: period, target: target)
            }
        }
    }

    private var leftoverFooter: String {
        previousLeftover >= 0
            ? "What you didn't spend last period is added to this one automatically."
            : "You spent more than you had last period, so it's taken off this one."
    }

    /// Saves last period's left-over money: it goes out as savings in this period.
    private func moveLeftover(to goal: SavingsGoal) {
        let amount = previousLeftover
        let order = ((period.fixedCosts ?? []).map(\.sortOrder).max() ?? 0) + 1
        let cost = PeriodFixedCost(name: "To " + goal.name, amount: amount, isSavings: true,
                                   sortOrder: order, templateKey: "", detail: "Left over from last period")
        context.insert(cost)
        cost.period = period
        goal.savedAmount += amount
        context.saveOrReport()
        movedToGoalName = goal.name
    }
}
