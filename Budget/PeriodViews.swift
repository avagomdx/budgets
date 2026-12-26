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
    /// A fixed cost in this period.
    case edit(PeriodFixedCost)
    /// A fixed cost that isn't charged in this period (e.g. a yearly one).
    case template(FixedCostTemplate)
    case add

    var id: String {
        switch self {
        case .edit(let cost): return "edit-\(cost.persistentModelID.hashValue)"
        case .template(let template): return "template-" + template.key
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
                    AmountRow(title: entry.name, amount: entry.money)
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
                        AmountRow(title: entry.name, subtitle: entry.date.dayTitle, amount: entry.money, sign: "+ ")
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
            Text("\(Image(systemName: "building.columns")) Recognised at your bank.")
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
            AmountRow(title: L("Total fixed costs"), amount: period.totalFixedCosts)
                .fontWeight(.semibold)
        }

        let keys = Set(costs.map(\.templateKey))
        let notThisPeriod = templates.filter { !keys.contains($0.key) }.sorted { $0.sortOrder < $1.sortOrder }
        if !notThisPeriod.isEmpty {
            Section {
                ForEach(notThisPeriod) { template in
                    Button {
                        onSelect(.template(template))
                    } label: {
                        AmountRow(title: template.name,
                                  subtitle: template.frequency.title + " · " + template.frequency.perLabel,
                                  amount: template.money, color: .secondary)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            } header: {
                Text("Not charged this period")
            }
        }
    }

    /// In the current period: whether it has gone out yet.
    private func subtitle(for cost: PeriodFixedCost) -> String {
        let base = status(of: cost)
        guard let loan = templates.first(where: { $0.key == cost.templateKey })?.loan else { return base }
        return base + "\n" + loan.text.capitalizedFirst
    }

    private func status(of cost: PeriodFixedCost) -> String {
        guard period.isCurrent else { return cost.detail.localizedText }
        let hasBank = connections.contains { $0.isValid }
        let left = FixedCostStatus.stillToPay(cost, templates: templates, hasBank: hasBank)
        let status = left <= 0 ? L("paid") : L("not paid yet")
        return cost.detail.isEmpty ? status.capitalizedFirst : cost.detail.localizedText + " · " + status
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
            HStack(spacing: 12) {
                // Its category, or an icon that goes with its name.
                CategoryIcon(icon: cost.category?.icon ?? CategoryFactory.icon(for: cost.name),
                             color: cost.category?.color ?? .gray, size: 30)
                    .overlay(alignment: .bottomTrailing) {
                        if isLinkedToBank(cost) {
                            Image(systemName: "building.columns.fill")
                                .font(.system(size: 8))
                                .foregroundStyle(Color.primary)
                                .padding(3)
                                .background(.regularMaterial, in: Circle())
                                .offset(x: 5, y: 5)
                        }
                    }
                AmountRow(title: cost.name, subtitle: subtitle(for: cost), amount: cost.money)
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
    @Query(sort: \ExpectedIncome.date) private var expected: [ExpectedIncome]
    @State private var editingExpected: ExpectedIncome?
    @State private var addingExpected = false

    var body: some View {
        List {
            PeriodIncomeSections(period: period) { target = $0 }

            Section {
                ForEach(expected) { item in
                    Button {
                        editingExpected = item
                    } label: {
                        AmountRow(title: item.name,
                                  subtitle: item.date.formatted(.dateTime.day().month(.wide).year())
                                      + (item.repeatsYearly ? L(" · every year") : ""),
                                  amount: item.money, sign: "+ ")
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                Button {
                    addingExpected = true
                } label: {
                    Label("Add income you expect", systemImage: "plus")
                }
            } header: {
                Text("Expected later")
            } footer: {
                Text("For example holiday pay or a tax refund. It moves to its own period by itself.")
            }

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
        .sheet(item: $editingExpected) { item in
            ExpectedIncomeEditView(item: item)
        }
        .sheet(isPresented: $addingExpected) {
            ExpectedIncomeEditView(item: nil)
        }
    }
}

struct PeriodFixedCostsView: View {
    @Query private var connections: [BankConnection]
    let period: BudgetPeriod
    @State private var target: FixedCostEditTarget?

    var body: some View {
        List {
            PeriodFixedCostSections(period: period) { target = $0 }

            Section {
                if connections.contains(where: { $0.isValid }) {
                    NavigationLink {
                        FixedCostImportView()
                    } label: {
                        Label("Find fixed costs in your bank", systemImage: "building.columns")
                    }
                    NavigationLink {
                        FixedCostCheckView()
                    } label: {
                        Label("Check fixed costs with your bank", systemImage: "checklist")
                    }
                }
                NavigationLink {
                    AssignCategoriesView()
                } label: {
                    Label("Give fixed costs a category", systemImage: "tag")
                }
            }
        }
        .navigationTitle("Fixed costs")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $target) { target in
            FixedCostEditView(period: period, target: target)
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
                ? L("Added to this period, the periods after it, and every new period.")
                : L("Only added to this period.")
        }
        return fromNowOn
            ? L("Changes this period, the periods after it, and every new period.")
            : L("Only this period changes. Other periods stay as they are.")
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
    @State private var fromNowOn = true
    @State private var confirmingDelete = false

    init(period: BudgetPeriod, target: IncomeEditTarget) {
        self.period = period
        switch target {
        case .edit(let entry):
            self.entry = entry
            self.isExtra = entry.isExtra
            _name = State(initialValue: entry.name)
            _amountText = State(initialValue: entry.money.editableAmountOrEmpty)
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

    private var amount: Decimal? { amountText.parsedNonNegativeAmount }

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
                        Button("Delete", role: .destructive) { confirmingDelete = true }
                    }
                }
            }
            .confirmationDialog("Delete \(name)?", isPresented: $confirmingDelete, titleVisibility: .visible) {
                if let source = linkedSource {
                    Button("From now on", role: .destructive) {
                        for later in laterPeriods {
                            for copy in later.incomes ?? [] where copy.sourceKey == source.key {
                                context.delete(copy)
                            }
                        }
                        if let entry { context.delete(entry) }
                        context.delete(source)
                        context.saveOrReport()
                        dismiss()
                    }
                }
                Button(linkedSource == nil ? "Delete" : "Only this period", role: .destructive) {
                    if let entry { context.delete(entry) }
                    context.saveOrReport()
                    dismiss()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(linkedSource == nil
                     ? "It's removed from this period."
                     : "From now on: it's removed from this and later periods, and new periods won't have it. Earlier periods keep it.")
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
            entry.money = amount
            if isExtra { entry.date = date }
            if fromNowOn, let source = linkedSource {
                source.name = trimmed
                source.money = amount
                for later in laterPeriods {
                    for copy in later.incomes ?? [] where copy.sourceKey == source.key {
                        copy.name = trimmed
                        copy.money = amount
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
        Haptics.success()
        Toast.shared.show(L("\(trimmed) saved"))
        dismiss()
    }
}

/// The one screen to add or change a fixed cost (or savings): from Plan, the check-in, the
/// fixed cost check, and Home. "From now on" changes it for good (with how often and when it's
/// charged); "Only this period" changes just this period's amount.
struct FixedCostEditView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Query(sort: \FixedCostTemplate.sortOrder) private var templates: [FixedCostTemplate]

    let period: BudgetPeriod
    private let cost: PeriodFixedCost?
    private let givenTemplate: FixedCostTemplate?

    @State private var name: String
    @State private var amountText: String
    @State private var frequency: CostFrequency
    @State private var mode: ChargeMode
    @State private var anchorDate: Date
    @State private var isSavings: Bool
    @State private var category: BudgetCategory?
    @State private var fromNowOn: Bool
    @State private var confirmingDelete = false
    @State private var isLoan = false
    @State private var loanText = ""
    @State private var rateText = ""
    @State private var isSubscription = false
    @State private var hasCancelBy = false
    @State private var cancelBy = Calendar.current.date(byAdding: .month, value: 1, to: .now) ?? .now

    init(period: BudgetPeriod, target: FixedCostEditTarget, amount: Decimal? = nil) {
        self.period = period
        var template: FixedCostTemplate?
        switch target {
        case .edit(let cost):
            self.cost = cost
            template = nil
        case .template(let item):
            self.cost = nil
            template = item
        case .add:
            self.cost = nil
            template = nil
        }
        self.givenTemplate = template
        // Filled in below once the linked default is known (in onAppear); start with what we have.
        _name = State(initialValue: template?.name ?? cost?.name ?? "")
        let startAmount = amount ?? template?.money ?? cost?.money
        _amountText = State(initialValue: startAmount?.editableAmountOrEmpty ?? "")
        _frequency = State(initialValue: template?.frequency ?? .monthly)
        _mode = State(initialValue: template?.mode ?? .whenDue)
        _anchorDate = State(initialValue: template?.anchorDate ?? period.startDate)
        _isSavings = State(initialValue: template?.isSavings ?? cost?.isSavings ?? false)
        _category = State(initialValue: template?.category ?? cost?.category)
        _fromNowOn = State(initialValue: true)
    }

    /// The default this cost belongs to.
    private var template: FixedCostTemplate? {
        if let givenTemplate { return givenTemplate }
        guard let key = cost?.templateKey, !key.isEmpty else { return nil }
        return templates.first { $0.key == key }
    }

    private var isNew: Bool { cost == nil && givenTemplate == nil }

    /// Only this period's copy can be changed on its own.
    private var canChooseScope: Bool { cost != nil }

    private var amount: Decimal? { amountText.parsedAmount }

    private var canSave: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && amount != nil
    }

    var body: some View {
        NavigationStack {
            Form {
                if canChooseScope {
                    ChangeScopePicker(fromNowOn: $fromNowOn, isNew: false)
                }

                if fromNowOn || !canChooseScope {
                    FixedCostFields(name: $name, amountText: $amountText, frequency: $frequency,
                                    mode: $mode, anchorDate: $anchorDate, isSavings: $isSavings)
                } else {
                    Section {
                        TextField("Name", text: $name)
                        AmountField(placeholder: "0.00", text: $amountText)
                        Toggle("This is savings", isOn: $isSavings)
                    } footer: {
                        Text(L("What's charged in ") + AppFormat.periodTitle(start: period.startDate, lastDay: period.lastDay) + ".")
                    }
                }

                Section {
                    CategoryPickerRow(selection: $category)
                } footer: {
                    Text("The category counts for every period.")
                }

                if (fromNowOn || !canChooseScope) && !isSavings {
                    if !isLoan { subscriptionSection }
                    if !isSubscription { loanSection }
                }

                if let template {
                    PriceHistorySection(template: template)
                    FixedCostBankSection(template: template)
                }

                if !isNew {
                    Section {
                        Button("Delete", role: .destructive) { confirmingDelete = true }
                    }
                }
            }
            .navigationTitle(isNew ? "New fixed cost" : "Fixed cost")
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
            .confirmationDialog("Delete \(name)?", isPresented: $confirmingDelete, titleVisibility: .visible) {
                if let template {
                    Button("From now on", role: .destructive) {
                        PeriodManager.removeFromNowOn(template, startingAt: period, context: context)
                        dismiss()
                    }
                }
                if let cost {
                    Button("Only this period", role: .destructive) {
                        context.delete(cost)
                        context.saveOrReport()
                        dismiss()
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(template == nil
                     ? "It's removed from this period."
                     : "From now on: it's removed from this and later periods, and new periods won't have it. Earlier periods keep it.")
            }
            .onAppear(perform: loadTemplate)
            .onChange(of: fromNowOn) { _, forGood in
                // From now on: the amount per week/quarter/year. Only this period: what's charged now.
                guard let cost, let template, template.frequency != .monthly else { return }
                amountText = (forGood ? template.money : cost.money).editableAmountOrEmpty
            }
        }
    }

    private var loanDate: Date {
        // What you filled in before still counts from that day.
        guard let template, template.isLoan, loanText.parsedAmount == template.loanMoney else { return .now }
        return template.loanDate ?? .now
    }

    private var loan: LoanState? {
        guard isLoan, let owed = loanText.parsedAmount, let amount else { return nil }
        return LoanState.make(owed: owed, on: loanDate, yearlyRate: rateText.parsedNonNegativeAmount ?? 0,
                              spec: FixedCostSpec(amount: amount, frequency: frequency, mode: mode, anchorDate: anchorDate))
    }

    private var subscriptionSection: some View {
        Section {
            Toggle("Subscription", isOn: $isSubscription.animation(.budgetChange))
            if isSubscription {
                Toggle("Remind me to cancel", isOn: $hasCancelBy.animation(.budgetChange))
                if hasCancelBy {
                    DatePicker("Last day to cancel", selection: $cancelBy, displayedComponents: .date)
                }
            }
        } footer: {
            if isSubscription, hasCancelBy {
                Text(L("You get a reminder a week before") + (frequency == .yearly ? L(", every year.") : "."))
            }
        }
    }

    private var loanSection: some View {
        Section {
            Toggle("Pays off a loan", isOn: $isLoan.animation(.budgetChange))
            if isLoan {
                HStack {
                    Text("Still owed")
                    AmountField(placeholder: "0.00", text: $loanText)
                }
                HStack {
                    Text("Interest a year (%)")
                    TextField("0", text: $rateText)
                        .keyboardType(.decimalPad)
                        .multilineTextAlignment(.trailing)
                }
            }
        } footer: {
            if isLoan {
                Text(loan.map(\.text) ?? L("Fill in what you still owe today, and see when it's paid off."))
            }
        }
    }

    /// For a cost from a default: show the default's details (how often, per occurrence).
    private func loadTemplate() {
        if let template, template.isSubscription {
            isSubscription = true
            hasCancelBy = template.cancelBy != nil
            cancelBy = template.nextCancelBy() ?? cancelBy
        }
        if let template, template.isLoan {
            isLoan = true
            loanText = template.loanMoney.editableAmount
            rateText = template.loanRate > 0 ? template.loanRate.editableAmount : ""
        }
        guard cost != nil, let template else { return }
        frequency = template.frequency
        mode = template.mode
        anchorDate = template.anchorDate
        if frequency != .monthly {
            amountText = template.money.editableAmountOrEmpty
        }
    }

    private func save() {
        guard let amount else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let applyForGood = fromNowOn || !canChooseScope

        if applyForGood {
            let target: FixedCostTemplate
            if let template {
                target = template
                target.rename(to: trimmed)
            } else {
                let order = (templates.map(\.sortOrder).max() ?? -1) + 1
                target = FixedCostTemplate(name: trimmed, amount: amount, frequency: frequency, mode: mode,
                                           anchorDate: anchorDate, isSavings: isSavings, sortOrder: order)
                context.insert(target)
                // A cost that was only in this period now belongs to the new default.
                cost?.templateKey = target.key
            }
            target.money = amount
            target.frequency = frequency
            target.mode = mode
            target.anchorDate = anchorDate
            target.isSavings = isSavings
            target.category = category
            target.isSubscription = isSubscription && !isSavings
            target.cancelBy = target.isSubscription && hasCancelBy ? cancelBy : nil
            let owed = isLoan && !isSavings ? loanText.parsedAmount ?? 0 : 0
            target.loanDate = owed > 0 ? loanDate : nil
            target.loanMoney = owed
            target.loanRate = owed > 0 ? rateText.parsedNonNegativeAmount ?? 0 : 0
            PeriodManager.applyFromNowOn(target, startingAt: period, context: context)
        } else if let cost {
            cost.name = trimmed
            cost.money = amount
            cost.isSavings = isSavings
            cost.detail = PeriodFixedCost.changedDetail
            cost.category = category
            if let template {
                template.category = category
                PeriodManager.syncCategory(of: template, context: context)
            }
        }
        context.saveOrReport()
        Notifications.rescheduleFixedCosts(context: context)
        Haptics.success()
        Toast.shared.show(L("Fixed cost saved"))
        dismiss()
    }
}

// MARK: - New-period check-in

struct CheckInView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \BudgetPeriod.startDate) private var periods: [BudgetPeriod]
    @Query private var expenses: [Expense]
    @Query(sort: \SavingsGoal.createdAt) private var goals: [SavingsGoal]
    @AppStorage(Saving.leftoverGoalKey) private var leftoverGoal = ""

    let period: BudgetPeriod
    @State private var incomeTarget: IncomeEditTarget?
    @State private var costTarget: FixedCostEditTarget?
    @State private var celebrates = false

    /// Left over from earlier periods; added to this period automatically.
    private var previousLeftover: Decimal {
        PeriodManager.carriedOver(into: period, expenses: expenses)
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(spacing: 6) {
                        Image(systemName: "party.popper.fill")
                            .font(.system(size: 44))
                            .foregroundStyle(Color.accentColor.gradient)
                            .symbolEffect(.bounce, value: celebrates)
                            .padding(.bottom, 4)
                        Text("It's payday!")
                            .font(.title.bold())
                        Text(AppFormat.periodTitle(start: period.startDate, lastDay: period.lastDay))
                            .font(.headline)
                            .foregroundStyle(.secondary)
                        Text("Check your income and fixed costs for this period. Tap an item to change it.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                }
                .listRowBackground(Color.clear)

                if let previous = PeriodManager.previous(of: period, in: periods) {
                    Section {
                        NavigationLink {
                            LookBackView(period: previous)
                        } label: {
                            IconLabel(L("How did last period go?"), icon: "clock.arrow.circlepath", color: .purple,
                                      subtitle: L("Budgets, savings and where it went"))
                        }
                    }
                }

                PeriodIncomeSections(period: period, showsExtra: false) { incomeTarget = $0 }

                if previousLeftover != 0 {
                    Section {
                        AmountRow(title: L("From last period"), amount: previousLeftover,
                                  color: previousLeftover < 0 ? Color.red : Color.primary)
                        if previousLeftover > 0 && !goals.isEmpty {
                            Picker("It goes to", selection: $leftoverGoal) {
                                Text("This period").tag("")
                                ForEach(goals) { Text($0.name).tag($0.key) }
                            }
                        }
                    } footer: {
                        Text(leftoverFooter)
                    }
                }

                PeriodFixedCostSections(period: period) { costTarget = $0 }

                BudgetCheckSection(period: period)

                Section {
                    AmountRow(title: L("Left to spend this period"),
                              amount: previousLeftover + period.availableToSpend - (chosenGoal == nil ? 0 : previousLeftover))
                        .fontWeight(.semibold)
                }
            }
            .navigationTitle("New period")
            .navigationBarTitleDisplayMode(.inline)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                BottomButton(title: L("Start this period")) {
                    Haptics.success()
                    if let chosenGoal {
                        Saving.moveLeftover(previousLeftover, to: chosenGoal, in: period, context: context)
                    }
                    period.isCheckedIn = true
                    context.saveOrReport()
                }
            }
            .task {
                try? await Task.sleep(for: .milliseconds(400))
                celebrates = true
            }
            .sheet(item: $incomeTarget) { target in
                IncomeEntryEditView(period: period, target: target)
            }
            .sheet(item: $costTarget) { target in
                FixedCostEditView(period: period, target: target)
            }
        }
    }

    /// The goal that gets what's left, if there is something left.
    private var chosenGoal: SavingsGoal? {
        guard previousLeftover > 0, !leftoverGoal.isEmpty else { return nil }
        return goals.first { $0.key == leftoverGoal }
    }

    private var leftoverFooter: String {
        if let chosenGoal {
            return L("What you didn't spend goes to \(chosenGoal.name), at every payday until you change it here.")
        }
        return previousLeftover >= 0
            ? L("What you didn't spend last period is added to this one automatically.")
            : L("You spent more than you had last period, so it's taken off this one.")
    }
}

/// In the payday check: budgets that don't match what you really spend.
struct BudgetCheckSection: View {
    let period: BudgetPeriod
    @Environment(\.modelContext) private var context
    @Query private var expenses: [Expense]
    @Query(sort: \BudgetCategory.sortOrder) private var categories: [BudgetCategory]
    @Query(sort: \BudgetPeriod.startDate) private var periods: [BudgetPeriod]

    var body: some View {
        let data = SpendingAnalysis.Inputs(context: context, expenses: expenses, categories: categories, periods: periods)
        let suggestions = SpendingAnalysis.suggestions(for: categories, data: data, ranges: SpendingAnalysis.ranges(periods: periods))
        let count = categories.filter { category in
            suggestions[category.persistentModelID].map { $0.amount != period.baseBudget(for: category) } ?? false
        }.count
        Section {
            NavigationLink {
                PeriodBudgetsView(period: period)
            } label: {
                AmountRow(title: L("Budgets"), subtitle: L("Same as last period"), amount: period.totalBudgets)
            }
            if count > 0 {
                NavigationLink {
                    SuggestBudgetsView(period: period)
                } label: {
                    IconLabel(count == 1 ? L("1 budget could be better") : L("\(count) budgets could be better"),
                              icon: "wand.and.stars", color: .purple, subtitle: L("From what you spent in your last periods"))
                }
            }
        } header: {
            Text("Budgets")
        }
    }
}
