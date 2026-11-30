import SwiftUI
import SwiftData

// MARK: - Transactions to check (added by the automatic sync)

/// The list of new bank payments to check, as a section. Shown at the top of Transactions.
struct ToCheckSection: View {
    /// Set when you swipe "What is this?"; the screen showing this section presents the menu.
    @Binding var classifying: Expense?

    @Environment(\.modelContext) private var context
    @Query(filter: #Predicate<Expense> { $0.needsReview == true }, sort: \Expense.date, order: .reverse)
    private var items: [Expense]
    @Query(sort: \BudgetCategory.sortOrder) private var categories: [BudgetCategory]
    @Query private var rules: [CategoryRule]

    private struct RuleOffer: Identifiable {
        let id = UUID()
        let pattern: String
        let merchant: String
        let category: BudgetCategory
    }

    @State private var ruleOffer: RuleOffer?
    @State private var newCategoryFor: Expense?

    private var headerTitle: String {
        "To check (\(items.count))"
    }

    var body: some View {
        if !items.isEmpty {
            Section {
                ForEach(items) { expense in
                    row(for: expense)
                }
                .onDelete { offsets in
                    for index in offsets {
                        let expense = items[index]
                        BankSync.dismiss(externalID: expense.externalID)
                        context.delete(expense)
                    }
                    try? context.save()
                }
            } header: {
                HStack {
                    Text(headerTitle)
                    Spacer()
                    Button("Confirm all") {
                        for expense in items {
                            expense.needsReview = false
                        }
                        try? context.save()
                    }
                    .font(.caption.weight(.semibold))
                    .textCase(nil)
                }
            } footer: {
                Text("New payments from your bank. Check the category and tap ✓. Swipe right if it's a fixed cost, planned payment, ATM withdrawal or not an expense at all.")
            }
            .newCategoryAlert(isPresented: Binding(get: { newCategoryFor != nil },
                                                   set: { if !$0 { newCategoryFor = nil } })) { category in
                if let expense = newCategoryFor {
                    change(expense, to: category)
                }
            }
            .confirmationDialog(ruleOffer.map { "Always put \($0.merchant) in \($0.category.name)?" } ?? "",
                                isPresented: Binding(get: { ruleOffer != nil }, set: { if !$0 { ruleOffer = nil } }),
                                titleVisibility: .visible,
                                presenting: ruleOffer) { offer in
                Button("Always") {
                    addRule(offer)
                }
                Button("Only this one", role: .cancel) {
                    ruleOffer = nil
                }
            }
        }
    }

    private func row(for expense: Expense) -> some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 6) {
                Text(expense.note.isEmpty ? "Bank payment" : expense.note)
                    .lineLimit(1)
                Text("\(expense.date.dayTitle) · \(expense.amount.asCurrency)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                categoryMenu(for: expense)
            }
            Spacer()
            Button {
                confirm(expense)
            } label: {
                Image(systemName: "checkmark.circle.fill")
                    .font(.title2)
                    .foregroundStyle(Color.accentColor)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Confirm")
        }
        .padding(.vertical, 2)
        .swipeActions(edge: .leading) {
            Button {
                classifying = expense
            } label: {
                Label("What is this?", systemImage: "questionmark.circle")
            }
            .tint(.blue)
        }
    }

    private func categoryMenu(for expense: Expense) -> some View {
        Menu {
            Button("None") {
                expense.category = nil
                try? context.save()
            }
            ForEach(categories) { category in
                Button {
                    change(expense, to: category)
                } label: {
                    Label(category.name, systemImage: category.icon)
                }
            }
            Divider()
            Button {
                newCategoryFor = expense
            } label: {
                Label("New category…", systemImage: "plus")
            }
        } label: {
            HStack(spacing: 4) {
                if let category = expense.category {
                    CategoryIcon(category: category, size: 20)
                    Text(category.name)
                } else {
                    Text("Choose category")
                }
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption2)
            }
            .font(.caption)
        }
    }

    private func change(_ expense: Expense, to category: BudgetCategory) {
        let previous = expense.category?.persistentModelID
        expense.category = category
        try? context.save()
        let pattern = MerchantKey.make(expense.note)
        let alreadyRule = rules.contains { $0.pattern == pattern && $0.category?.persistentModelID == category.persistentModelID }
        if previous != category.persistentModelID, !pattern.isEmpty, !alreadyRule {
            ruleOffer = RuleOffer(pattern: pattern, merchant: expense.note, category: category)
        }
    }

    private func confirm(_ expense: Expense) {
        expense.needsReview = false
        try? context.save()
    }

    private func addRule(_ offer: RuleOffer) {
        for rule in rules where rule.pattern == offer.pattern {
            context.delete(rule)
        }
        let rule = CategoryRule(pattern: offer.pattern)
        context.insert(rule)
        rule.category = offer.category

        // Apply it to the other payments in this list too.
        for expense in items where MerchantKey.make(expense.note) == offer.pattern {
            expense.category = offer.category
        }
        try? context.save()
        ruleOffer = nil
    }
}

/// The "to check" list on its own screen (opened from the banner on Home).
struct ReviewView: View {
    @Environment(\.modelContext) private var context
    @Query(filter: #Predicate<Expense> { $0.needsReview == true }) private var items: [Expense]
    @State private var classifying: Expense?

    var body: some View {
        List {
            if items.isEmpty {
                ContentUnavailableView("All checked", systemImage: "checkmark.circle",
                                       description: Text("New bank payments will show up here."))
                    .listRowBackground(Color.clear)
            }
            ToCheckSection(classifying: $classifying)
        }
        .transactionKindActions(for: $classifying)
        .navigationTitle("To check")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable {
            await BankSync.syncIfNeeded(context: context, force: true)
        }
    }
}

// MARK: - "What is this payment?"

/// One menu for bank payments that aren't ordinary expenses: a fixed cost, a planned payment,
/// cash from an ATM, or not an expense at all (like a transfer). Set the binding to show it.
@MainActor
struct TransactionKindActions: ViewModifier {
    @Binding var expense: Expense?

    @Environment(\.modelContext) private var context
    @State private var markingFixed: Expense?
    @State private var linkingPlanned: Expense?

    func body(content: Content) -> some View {
        content
            .confirmationDialog("What is this payment?",
                                isPresented: Binding(get: { expense != nil }, set: { if !$0 { expense = nil } }),
                                titleVisibility: .visible,
                                presenting: expense) { item in
                Button("One of my fixed costs") {
                    markingFixed = item
                }
                Button("A planned payment") {
                    linkingPlanned = item
                }
                Button("Cash from an ATM") {
                    CashWallet.convertToWithdrawal(item, context: context)
                }
                Button("Not an expense (e.g. a transfer)", role: .destructive) {
                    BankSync.dismiss(externalID: item.externalID)
                    context.delete(item)
                    try? context.save()
                }
                Button("Cancel", role: .cancel) {}
            } message: { item in
                Text(item.note + " · " + item.amount.asCurrency + ". It won't be counted as an expense.")
            }
            .sheet(item: $markingFixed) { item in
                MarkFixedCostView(expense: item)
            }
            .sheet(item: $linkingPlanned) { item in
                LinkPlannedPaymentView(expense: item)
            }
    }
}

extension View {
    func transactionKindActions(for expense: Binding<Expense?>) -> some View {
        modifier(TransactionKindActions(expense: expense))
    }
}

/// Banner that links to the review list when there's something to check.
struct ReviewBanner: View {
    let count: Int

    private var title: String {
        count == 1 ? "1 new payment to check" : "\(count) new payments to check"
    }

    var body: some View {
        NavigationLink {
            ReviewView()
        } label: {
            Label(title, systemImage: "tray.full")
                .foregroundStyle(.orange)
                .fontWeight(.medium)
        }
    }
}

// MARK: - Category rules

struct RulesView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \CategoryRule.pattern) private var rules: [CategoryRule]
    @State private var adding = false

    var body: some View {
        List {
            Section {
                if rules.isEmpty {
                    Text("No rules yet. When you change a category in \"To check\", the app offers to make a rule.")
                        .foregroundStyle(.secondary)
                }
                ForEach(rules) { rule in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Contains \"\(rule.pattern)\"")
                            Text(rule.category?.name ?? "No category")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if let category = rule.category {
                            CategoryIcon(category: category, size: 26)
                        }
                    }
                }
                .onDelete { offsets in
                    for index in offsets {
                        context.delete(rules[index])
                    }
                    try? context.save()
                }

                Button {
                    adding = true
                } label: {
                    Label("Add rule", systemImage: "plus")
                }
            } footer: {
                Text("Rules go before the built-in shop list. They're used for imported and synced payments, and by Auto-categorize.")
            }
        }
        .navigationTitle("Category rules")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            EditButton()
        }
        .sheet(isPresented: $adding) {
            RuleEditView()
        }
    }
}

struct RuleEditView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @State private var pattern = ""
    @State private var category: BudgetCategory?

    private var canSave: Bool {
        !pattern.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && category != nil
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("e.g. tikkie jan", text: $pattern)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    CategoryPickerRow(selection: $category)
                } footer: {
                    Text("Payments whose name or description contains this text get this category.")
                }
            }
            .navigationTitle("New rule")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        let rule = CategoryRule(pattern: pattern)
                        context.insert(rule)
                        rule.category = category
                        try? context.save()
                        dismiss()
                    }
                    .disabled(!canSave)
                }
            }
        }
    }
}

// MARK: - Marking a bank payment as a fixed cost

/// Links a bank payment to one of your fixed costs, so payments to this merchant
/// are no longer imported as expenses (fixed costs are already deducted from your period).
struct MarkFixedCostView: View {
    let merchantName: String
    let merchantKey: String
    let amount: Double
    let date: Date
    let category: BudgetCategory?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Query(sort: \FixedCostTemplate.sortOrder) private var templates: [FixedCostTemplate]
    @Query(sort: \BudgetPeriod.startDate) private var periods: [BudgetPeriod]

    init(expense: Expense) {
        merchantName = expense.note.isEmpty ? "this merchant" : expense.note
        merchantKey = MerchantKey.make(expense.note)
        amount = expense.amount
        date = expense.date
        category = expense.category
    }

    private var newCostTitle: String {
        "Add as new monthly fixed cost (" + amount.asCurrency + ")"
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("Fixed costs are already deducted from your period. Payments to \(merchantName) will no longer be imported as expenses, and the ones already imported are removed.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                if !templates.isEmpty {
                    Section {
                        ForEach(templates) { template in
                            Button {
                                mark(as: template)
                            } label: {
                                HStack {
                                    Text(template.name)
                                        .foregroundStyle(Color.primary)
                                    Spacer()
                                    Text(template.amount.asCurrency)
                                        .monospacedDigit()
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    } header: {
                        Text("Which fixed cost is it?")
                    }
                }

                Section {
                    Button(newCostTitle) {
                        addNewFixedCost()
                    }
                    Button("Not in my fixed costs, just skip it") {
                        mark(as: nil)
                    }
                }
            }
            .navigationTitle("Fixed cost")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }

    private func mark(as template: FixedCostTemplate?) {
        FixedCostMatcher.markAsFixedCost(merchantKey: merchantKey, template: template, context: context)
        dismiss()
    }

    private func addNewFixedCost() {
        let order = (templates.map(\.sortOrder).max() ?? -1) + 1
        let template = FixedCostTemplate(name: merchantName, amount: amount, frequency: .monthly, mode: .whenDue,
                                         anchorDate: date, isSavings: false, sortOrder: order)
        template.addBankKey(merchantKey)
        context.insert(template)
        template.category = category
        try? context.save()
        FixedCostMatcher.markAsFixedCost(merchantKey: merchantKey, template: template, context: context)
        if let current = periods.last(where: { $0.isCurrent }) {
            PeriodManager.addMissingDefaultFixedCosts(to: current, context: context)
        }
        dismiss()
    }
}
