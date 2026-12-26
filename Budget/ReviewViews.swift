import SwiftUI
import SwiftData

// MARK: - Shared payment actions

/// "Always put Albert Heijn in Groceries?": offered whenever you give a bank payment another category.
struct RuleOffer: Identifiable {
    let id = UUID()
    let pattern: String
    let merchant: String
    let category: BudgetCategory
}

/// One way to delete a payment, change its category or make a shop rule, used on every screen.
@MainActor
enum PaymentActions {
    /// Deletes a payment. A bank payment is remembered, so the next sync doesn't add it again.
    static func delete(_ expense: Expense, context: ModelContext) {
        delete([expense], context: context)
    }

    /// The rule to offer after a bank payment got `category`, or nil (not from the bank, no shop
    /// name, or a rule already does this).
    static func ruleOffer(for expense: Expense, category: BudgetCategory, context: ModelContext) -> RuleOffer? {
        guard expense.source == "bank", !expense.hasParts else { return nil }
        let pattern = MerchantKey.make(expense.note)
        guard !pattern.isEmpty else { return nil }
        let rules = (try? context.fetch(FetchDescriptor<CategoryRule>())) ?? []
        if rules.contains(where: { $0.pattern == pattern && $0.limit == .any && $0.category?.persistentModelID == category.persistentModelID }) {
            return nil
        }
        return RuleOffer(pattern: pattern, merchant: expense.title, category: category)
    }

    /// Makes the rule, and puts the other payments to that shop that are still to check in it too.
    static func addRule(_ offer: RuleOffer, trusted: Bool = false, context: ModelContext) {
        let rules = (try? context.fetch(FetchDescriptor<CategoryRule>())) ?? []
        for rule in rules where rule.pattern == offer.pattern && rule.limit == .any {
            context.delete(rule)
        }
        let rule = CategoryRule(pattern: offer.pattern)
        context.insert(rule)
        rule.category = offer.category
        rule.isTrusted = trusted
        applyRules(context: context)
    }

    /// Puts payments that are still to check in the category your rules say.
    static func applyRules(context: ModelContext) {
        context.saveOrReport()
        let rules = (try? context.fetch(FetchDescriptor<CategoryRule>())) ?? []
        let toCheck = (try? context.fetch(FetchDescriptor<Expense>(predicate: #Predicate { $0.needsReview == true }))) ?? []
        for expense in toCheck where !expense.hasParts {
            guard let rule = AutoCategory.rule(for: expense.note, amount: expense.money, in: rules) else { continue }
            expense.category = rule.category
        }
        context.saveOrReport()
        SpendingHistory.shared.touch()
    }

    /// Gives several payments a category at once, with "Undo".
    static func setCategory(_ category: BudgetCategory, for expenses: [Expense], context: ModelContext) {
        guard !expenses.isEmpty else { return }
        let before = expenses.map { ($0, $0.category, $0.needsReview) }
        for expense in expenses {
            expense.category = category
            expense.needsReview = false
        }
        context.saveOrReport()
        Toast.shared.show(L("\(expenses.count) in \(category.name)"), icon: category.icon, color: category.color,
                          actionTitle: L("Undo")) {
            for (expense, old, review) in before where expense.modelContext != nil {
                expense.category = old.flatMap { $0.modelContext == nil ? nil : $0 }
                expense.needsReview = review
            }
            context.saveOrReport()
        }
    }

    /// Your own name for a shop, for all its payments. Empty = the bank's name again.
    static func rename(_ expense: Expense, to name: String, context: ModelContext) {
        let text = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let newName = text == NiceName.make(expense.note) ? "" : text
        guard newName != expense.shownName else { return }
        let key = MerchantKey.make(expense.note)
        expense.shownName = newName
        guard !key.isEmpty else { return }
        for other in (try? context.fetch(FetchDescriptor<Expense>())) ?? []
        where other.source == "bank" && MerchantKey.make(other.note) == key {
            other.shownName = newName
        }
    }
}

extension View {
    /// Asks "Always put X in Y?" with "Always" and "Only this one". `onDone` runs after either.
    func ruleOfferDialog(_ offer: Binding<RuleOffer?>, onDone: (() -> Void)? = nil) -> some View {
        modifier(RuleOfferDialog(offer: offer, onDone: onDone))
    }

    /// Deletes a payment as soon as it's set, with "Undo" for a few seconds (the same everywhere).
    func deletePaymentDialog(_ expense: Binding<Expense?>, onDeleted: (() -> Void)? = nil) -> some View {
        modifier(DeletePaymentDialog(expense: expense, onDeleted: onDeleted))
    }
}

@MainActor
struct RuleOfferDialog: ViewModifier {
    @Binding var offer: RuleOffer?
    let onDone: (() -> Void)?
    @Environment(\.modelContext) private var context

    func body(content: Content) -> some View {
        content.confirmationDialog(offer.map { L("Always put \($0.merchant) in \($0.category.name)?") } ?? "",
                                   isPresented: Binding(get: { offer != nil }, set: { if !$0 { offer = nil } }),
                                   titleVisibility: .visible, presenting: offer) { item in
            Button("Always") {
                PaymentActions.addRule(item, context: context)
                offer = nil
                onDone?()
            }
            Button("Only this one", role: .cancel) {
                offer = nil
                onDone?()
            }
        } message: { _ in
            Text("Later payments to this shop get this category too.")
        }
    }
}

@MainActor
struct DeletePaymentDialog: ViewModifier {
    @Binding var expense: Expense?
    let onDeleted: (() -> Void)?
    @Environment(\.modelContext) private var context

    func body(content: Content) -> some View {
        content.onChange(of: expense?.persistentModelID) {
            guard let item = expense else { return }
            expense = nil
            onDeleted?()
            withAnimation(.budgetChange) {
                PaymentActions.delete(item, context: context)
            }
        }
    }
}

// MARK: - Transactions to check (added by the automatic sync)

/// The list of new bank payments to check, as a section. Shown at the top of Transactions.
struct ToCheckSection: View {
    /// Set when you swipe "What is this?"; the screen showing this section presents the menu.
    @Binding var classifying: Expense?
    /// Tapped, or swiped to share: also shown by the screen, because this section disappears once
    /// everything is checked.
    @Binding var editing: Expense?
    @Binding var sharing: Expense?

    @Environment(\.modelContext) private var context
    @Query(filter: #Predicate<Expense> { $0.needsReview == true }, sort: \Expense.date, order: .reverse)
    private var items: [Expense]
    @Query(sort: \BudgetCategory.sortOrder) private var categories: [BudgetCategory]
    @Query private var rules: [CategoryRule]

    @State private var ruleOffer: RuleOffer?
    @State private var deleting: Expense?
    @State private var confirmingAll = false

    private var headerTitle: String {
        L("To check (\(items.count))")
    }

    var body: some View {
        if !items.isEmpty {
            Section {
                ForEach(items) { expense in
                    row(for: expense)
                }
                .onDelete { offsets in
                    deleting = offsets.first.map { items[$0] }
                }
                if items.count > 1 {
                    Button {
                        confirmingAll = true
                    } label: {
                        Label("Confirm all \(items.count)", systemImage: "checkmark.circle")
                    }
                }
            } header: {
                Text(headerTitle)
            } footer: {
                Text("New payments from your bank. Check the category and tap ✓. Tap a payment to split it over categories or share it with others.")
            }
            .deletePaymentDialog($deleting)
            .confirmationDialog("Confirm all \(items.count) payments?", isPresented: $confirmingAll,
                                titleVisibility: .visible) {
                Button("Confirm all") {
                    withAnimation(.budgetChange) {
                        for expense in items {
                            expense.needsReview = false
                        }
                        context.saveOrReport()
                    }
                    Haptics.success()
                    Toast.shared.show(L("All checked"))
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("They keep the categories shown. \(items.filter { $0.category == nil }.count) have no category.")
            }
            .ruleOfferDialog($ruleOffer)
        }
    }

    private func row(for expense: Expense) -> some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 6) {
                Button {
                    editing = expense
                } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(expense.title)
                            .lineLimit(1)
                        Text(["\(expense.date.dayTitle) · \(expense.money.asCurrency)", expense.sharedText]
                            .compactMap { $0 }.joined(separator: " · "))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if expense.hasParts || !expense.alsoCounted.isEmpty {
                    Text(expense.categoryText ?? "").font(.caption)
                } else {
                    categoryMenu(for: expense)
                }
            }
            Spacer()
            Button {
                confirm(expense)
            } label: {
                Image(systemName: "checkmark.circle.fill")
                    .font(.title)
                    .foregroundStyle(Color.accentColor)
                    .padding(6)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressableStyle())
            .accessibilityLabel("Confirm")
        }
        .padding(.vertical, 2)
        .swipeActions(edge: .leading) {
            Button {
                classifying = expense
            } label: {
                Label("What is it?", systemImage: "questionmark.circle")
            }
            .tint(.blue)
            Button {
                sharing = expense
            } label: {
                Label("Shared", systemImage: "person.2")
            }
            .tint(.green)
        }
    }

    /// The same category menu as everywhere else (imports, fixed costs, uncertain shops).
    private func categoryMenu(for expense: Expense) -> some View {
        CategoryMenu(categories: categories, selection: Binding(
            get: { expense.category },
            set: { newValue in
                if let newValue {
                    change(expense, to: newValue)
                } else {
                    expense.category = nil
                    context.saveOrReport()
                }
            }))
    }

    private func change(_ expense: Expense, to category: BudgetCategory) {
        let previous = expense.category?.persistentModelID
        expense.category = category
        context.saveOrReport()
        if previous != category.persistentModelID {
            ruleOffer = PaymentActions.ruleOffer(for: expense, category: category, context: context)
        }
    }

    private func confirm(_ expense: Expense) {
        let isLast = items.count == 1
        let trust = ShopTrust.offer(after: expense, context: context)
        withAnimation(.budgetChange) {
            expense.needsReview = false
            context.saveOrReport()
        }
        ShopTrust.shared.offer = trust
        if isLast {
            Haptics.success()
            Toast.shared.show(L("All checked"))
        } else {
            Haptics.light()
        }
    }
}

/// The "to check" list on its own screen (opened from the banner on Home).
struct ReviewView: View {
    @Environment(\.modelContext) private var context
    @Query(filter: #Predicate<Expense> { $0.needsReview == true }) private var items: [Expense]
    @State private var classifying: Expense?
    @State private var editing: Expense?
    @State private var sharing: Expense?

    var body: some View {
        List {
            if items.isEmpty {
                ContentUnavailableView("All checked", systemImage: "checkmark.circle",
                                       description: Text("New bank payments will show up here."))
                    .listRowBackground(Color.clear)
            }
            ToCheckSection(classifying: $classifying, editing: $editing, sharing: $sharing)
        }
        .transactionKindActions(for: $classifying)
        .sheet(item: $editing) { expense in
            ExpenseFormView(expense: expense)
        }
        .sheet(item: $sharing) { expense in
            SplitExpenseSheet(expense: expense)
        }
        .navigationTitle("To check")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable {
            BankSync.syncNow(context: context)
        }
    }
}

// MARK: - "What is this payment?"

/// One menu for bank payments that aren't ordinary expenses: a fixed cost, a planned payment,
/// cash from an ATM, or not an expense at all (like a transfer). Set the binding to show it.
@MainActor
struct TransactionKindActions: ViewModifier {
    @Binding var expense: Expense?
    /// Runs when the payment was handled (e.g. to close the screen that showed it).
    var onDone: (() -> Void)? = nil

    @Environment(\.modelContext) private var context
    @State private var markingFixed: Expense?
    @State private var linkingPlanned: Expense?
    @State private var saving: Expense?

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
                Button("Money I'm saving") {
                    saving = item
                }
                Button("Cash from an ATM") {
                    CashWallet.convertToWithdrawal(item, context: context)
                    onDone?()
                }
                Button("Not spending (e.g. a transfer)", role: .destructive) {
                    PaymentActions.delete(item, context: context)
                    onDone?()
                }
                Button("Cancel", role: .cancel) {}
            } message: { item in
                Text(item.title + " · " + item.money.asCurrency + L(". It won't be counted as an expense."))
            }
            .sheet(item: $markingFixed, onDismiss: { onDone?() }) { item in
                MarkFixedCostView(expense: item)
            }
            .sheet(item: $linkingPlanned, onDismiss: { onDone?() }) { item in
                LinkPlannedPaymentView(expense: item)
            }
            .sheet(item: $saving, onDismiss: { onDone?() }) { item in
                ChooseGoalView(expense: item)
            }
    }
}

extension View {
    func transactionKindActions(for expense: Binding<Expense?>, onDone: (() -> Void)? = nil) -> some View {
        modifier(TransactionKindActions(expense: expense, onDone: onDone))
    }
}

/// Banner that links to the review list when there's something to check.
struct ReviewBanner: View {
    let count: Int

    private var title: String {
        count == 1 ? L("1 new payment to check") : L("\(count) new payments to check")
    }

    var body: some View {
        NavigationLink {
            ReviewView()
        } label: {
            IconLabel(title, icon: "tray.full.fill", color: .orange, subtitle: L("Check the categories"))
                .fontWeight(.medium)
        }
    }
}

// MARK: - Category rules

struct RulesView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \CategoryRule.pattern) private var rules: [CategoryRule]
    @State private var adding = false
    @State private var editing: CategoryRule?

    var body: some View {
        List {
            Section {
                if rules.isEmpty {
                    Text("No rules yet. When you change a category in \"To check\", the app offers to make a rule.")
                        .foregroundStyle(.secondary)
                }
                ForEach(rules) { rule in
                    Button {
                        editing = rule
                    } label: {
                        RuleRow(rule: rule)
                    }
                    .buttonStyle(.plain)
                }
                .onDelete { offsets in
                    for index in offsets {
                        context.delete(rules[index])
                    }
                    context.saveOrReport()
                }

                Button {
                    adding = true
                } label: {
                    Label("Add rule", systemImage: "plus")
                }
            } footer: {
                Text("Your rules go before everything else. Tap one to change it. ✓ means its payments don't have to be checked.")
            }
        }
        .navigationTitle("Category rules")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $adding) {
            RuleEditView()
        }
        .sheet(item: $editing) { rule in
            RuleEditView(rule: rule)
        }
    }
}

struct RuleRow: View {
    let rule: CategoryRule

    private var condition: String {
        switch rule.limit {
        case .any: return ""
        case .under: return L(" · under ") + rule.limitMoney.asCurrency
        case .over: return L(" · over ") + rule.limitMoney.asCurrency
        }
    }

    var body: some View {
        HStack(spacing: 12) {
            CategoryIcon(category: rule.category, size: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text("\"\(rule.pattern)\"" + condition)
                Text(rule.category?.name ?? L("No category"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if rule.isTrusted {
                Image(systemName: "checkmark.seal.fill")
                    .foregroundStyle(.green)
                    .accessibilityLabel("Checked by itself")
            }
        }
        .contentShape(Rectangle())
    }
}

struct RuleEditView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    private let rule: CategoryRule?
    @State private var pattern: String
    @State private var category: BudgetCategory?
    @State private var limit: CategoryRule.Limit
    @State private var limitText: String
    @State private var isTrusted: Bool

    init(rule: CategoryRule? = nil) {
        self.rule = rule
        _pattern = State(initialValue: rule?.pattern ?? "")
        _category = State(initialValue: rule?.category)
        _limit = State(initialValue: rule?.limit ?? .any)
        _limitText = State(initialValue: (rule?.limitMoney).flatMap { $0 > 0 ? $0.editableAmount : nil } ?? "")
        _isTrusted = State(initialValue: rule?.isTrusted ?? false)
    }

    private var canSave: Bool {
        !pattern.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && category != nil
            && (limit == .any || (limitText.parsedAmount ?? 0) > 0)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("e.g. tikkie jan", text: $pattern)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } header: {
                    Text("If the name has")
                }
                Section {
                    Picker("Amount", selection: $limit) {
                        ForEach(CategoryRule.Limit.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    if limit != .any {
                        TextField(Decimal(0).editableAmount, text: $limitText)
                            .keyboardType(.decimalPad)
                    }
                } header: {
                    Text("And the amount is")
                }
                Section {
                    CategoryPickerRow(selection: $category)
                } header: {
                    Text("Then it goes to")
                }
                Section {
                    Toggle("Check by itself", isOn: $isTrusted)
                } footer: {
                    Text("These payments don't show up under To check. A much higher amount than usual still does.")
                }
                if let rule {
                    Section {
                        Button("Delete rule", role: .destructive) {
                            dismiss()
                            context.delete(rule)
                            context.saveOrReport()
                        }
                    }
                }
            }
            .navigationTitle(rule == nil ? "New rule" : "Edit rule")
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
        let item = rule ?? CategoryRule(pattern: pattern)
        if rule == nil { context.insert(item) }
        item.pattern = pattern.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        item.category = category
        item.limit = limit
        item.limitMoney = limit == .any ? 0 : (limitText.parsedAmount ?? 0)
        item.isTrusted = isTrusted
        PaymentActions.applyRules(context: context)
        Haptics.success()
        dismiss()
    }
}

// MARK: - Marking a bank payment as a fixed cost

/// Links a bank payment to one of your fixed costs, so payments to this merchant
/// are no longer imported as expenses (fixed costs are already deducted from your period).
struct MarkFixedCostView: View {
    private let expense: Expense
    let merchantName: String
    let merchantKey: String
    let amount: Decimal
    let date: Date
    let category: BudgetCategory?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Query(sort: \FixedCostTemplate.sortOrder) private var templates: [FixedCostTemplate]
    @Query(sort: \BudgetPeriod.startDate) private var periods: [BudgetPeriod]

    init(expense: Expense) {
        self.expense = expense
        merchantName = expense.note.isEmpty ? L("this merchant") : expense.title
        merchantKey = MerchantKey.make(expense.note)
        amount = expense.money
        date = expense.date
        category = expense.category
    }

    private var newCostTitle: String {
        L("Add as new monthly fixed cost (") + amount.asCurrency + ")"
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text(merchantKey.isEmpty
                         ? "Fixed costs are already deducted from your period, so this payment is removed. Your bank doesn't say who was paid, so other payments stay as they are."
                         : "Fixed costs are already deducted from your period. Payments to \(merchantName) will no longer be imported as expenses, and the ones already imported are removed.")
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
                                    Text(template.money.asCurrency)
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
        if merchantKey.isEmpty {
            FixedCostMatcher.markAsFixedCost(single: expense, template: template, context: context)
        } else {
            FixedCostMatcher.markAsFixedCost(merchantKey: merchantKey, template: template, context: context)
        }
        dismiss()
    }

    private func addNewFixedCost() {
        let order = (templates.map(\.sortOrder).max() ?? -1) + 1
        let name = merchantKey.isEmpty ? L("New fixed cost") : merchantName
        let template = FixedCostTemplate(name: name, amount: amount, frequency: .monthly, mode: .whenDue,
                                         anchorDate: date, isSavings: false, sortOrder: order)
        template.addBankKey(merchantKey)
        context.insert(template)
        template.category = category
        context.saveOrReport()
        if let current = periods.last(where: { $0.isCurrent }) {
            PeriodManager.addMissingDefaultFixedCosts(to: current, context: context)
        }
        if merchantKey.isEmpty {
            FixedCostMatcher.markAsFixedCost(single: expense, template: template, context: context)
        } else {
            FixedCostMatcher.markAsFixedCost(merchantKey: merchantKey, template: template, context: context)
        }
        dismiss()
    }
}
