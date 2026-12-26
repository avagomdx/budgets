import SwiftUI
import SwiftData

/// The Transactions tab: new bank payments to check at the top, then everything in the period by day.
/// With a bank connected, typing in an expense is only for what the bank doesn't show (like cash).
struct ExpensesView: View {
    @Binding var showingAdd: Bool

    @Environment(\.modelContext) private var context
    @Query(sort: \Expense.date, order: .reverse) private var expenses: [Expense]
    @Query(sort: \IncomingPayment.date, order: .reverse) private var incoming: [IncomingPayment]
    @Query(sort: \BudgetPeriod.startDate) private var periods: [BudgetPeriod]
    @Query private var bankConnections: [BankConnection]
    @Query(sort: \BudgetCategory.sortOrder) private var categories: [BudgetCategory]
    @State private var selectedPeriodID: PersistentIdentifier?
    @State private var editing: Expense?
    @State private var searchText = ""
    @State private var showingImport = false
    @State private var classifying: Expense?
    @State private var confirmRemoveFixed = false
    @State private var deleting: Expense?
    @State private var editingIncoming: IncomingPayment?
    @State private var sharing: Expense?
    @State private var asking: BalanceGap?
    @State private var isFetchingPeriod = false
    @State private var fetchResult: String?
    @State private var filter = PaymentFilter()
    /// Choosing several payments, to change them together.
    @State private var isSelecting = false
    @State private var selected: Set<PersistentIdentifier> = []

    private var hasBank: Bool {
        bankConnections.contains { $0.isValid }
    }

    /// A payment out (an expense) or money in, in the list.
    private enum Item: Identifiable {
        case expense(Expense)
        case incoming(IncomingPayment)

        var id: PersistentIdentifier {
            switch self {
            case .expense(let expense): return expense.persistentModelID
            case .incoming(let payment): return payment.persistentModelID
            }
        }

        var date: Date {
            switch self {
            case .expense(let expense): return expense.date
            case .incoming(let payment): return payment.date
            }
        }
    }

    private struct DayGroup: Identifiable {
        let day: Date
        let items: [Item]
        var id: Date { day }
        /// What went out that day.
        var spent: Decimal {
            items.reduce(0) { total, item in
                if case .expense(let expense) = item { return total + expense.money }
                return total
            }
        }
    }

    private var isSearching: Bool { !searchText.trimmingCharacters(in: .whitespaces).isEmpty }

    /// By day. Without a search: this period, without the ones to check (those have their own
    /// sections). A search looks through everything you have.
    private func groups(for period: BudgetPeriod?) -> [DayGroup] {
        guard isSearching || period != nil else { return [] }
        func isShown(_ date: Date, needsCheck: Bool) -> Bool {
            isSearching || (period?.contains(date) == true && !needsCheck)
        }
        // A refund is shown as the money that came in, not a second time as an expense.
        let outgoing = expenses.filter {
            isShown($0.date, needsCheck: $0.needsReview) && $0.source != "refund"
                && filter.allows($0) && $0.matches(searchText)
        }
        let coming = filter.isOn && filter.account.isEmpty ? [] : incoming.filter {
            isShown($0.date, needsCheck: $0.needsCheck) && filter.allows($0) && $0.matches(searchText)
        }
        let items = outgoing.map(Item.expense) + coming.map(Item.incoming)
        let grouped = Dictionary(grouping: items) { Calendar.current.startOfDay(for: $0.date) }
        return grouped
            .map { DayGroup(day: $0.key, items: $0.value.sorted { $0.date > $1.date }) }
            .sorted { $0.day > $1.day }
    }

    /// "12 payments · € 345.20" while searching or filtering.
    private func foundText(_ groups: [DayGroup]) -> String {
        let count = groups.reduce(0) { $0 + $1.items.count }
        let spent = groups.reduce(Decimal(0)) { $0 + $1.spent }
        return (count == 1 ? L("1 payment") : L("\(count) payments")) + " · " + spent.asCurrency + L(" spent")
            + (isSearching ? L(", in all periods") : "")
    }

    private var emptyTitle: String {
        isSearching || filter.isOn ? L("No results") : L("No transactions")
    }

    private var emptyMessage: String {
        if isSearching { return L("Try another name, category or amount.") }
        if filter.isOn { return L("Nothing in this period fits the filter.") }
        return hasBank
            ? L("Payments from your bank show up here. Pull down to check for new ones.")
            : L("There are no expenses in this period yet.")
    }

    private func fixedBannerTitle(_ count: Int) -> String {
        count == 1 ? L("1 imported payment is a fixed cost") : L("\(count) imported payments are fixed costs")
    }

    var body: some View {
        let period = PeriodManager.resolve(selectedPeriodID, in: periods)
        let dayGroups = groups(for: period)
        let importedFixed = FixedCostMatcher.importedFixedCosts(in: expenses,
                                                                 keys: FixedCostMatcher.fixedKeys(context: context))

        NavigationStack {
            List {
                if !isSearching {
                    Section {
                        PeriodSwitcher(periods: periods, selectedID: $selectedPeriodID)
                    }
                }

                if filter.isOn || (isSearching && !dayGroups.isEmpty) {
                    foundSection(dayGroups)
                }

                if !isSearching && !filter.isOn && !isSelecting {
                    ToCheckSection(classifying: $classifying, editing: $editing, sharing: $sharing)
                    MoneyOutSection(asking: $asking)
                    IncomingToCheckSection(editing: $editingIncoming)
                }

                if !importedFixed.isEmpty && !isSearching && !isSelecting {
                    Section {
                        Button {
                            confirmRemoveFixed = true
                        } label: {
                            Label(fixedBannerTitle(importedFixed.count), systemImage: "pin.slash")
                                .foregroundStyle(.orange)
                                .fontWeight(.medium)
                        }
                    } footer: {
                        Text("Fixed costs are already taken off at the start of the period.")
                    }
                }

                if dayGroups.isEmpty {
                    ContentUnavailableView(
                        emptyTitle,
                        systemImage: isSearching || filter.isOn ? "magnifyingglass" : "tray",
                        description: Text(emptyMessage)
                    )
                    .listRowBackground(Color.clear)
                }

                ForEach(dayGroups) { group in
                    Section {
                        ForEach(group.items) { item in
                            switch item {
                            case .expense(let expense):
                                row(for: expense)
                            case .incoming(let payment):
                                Button {
                                    if !isSelecting { editingIncoming = payment }
                                } label: {
                                    IncomingRow(payment: payment)
                                }
                                .buttonStyle(.plain)
                                .opacity(isSelecting ? 0.4 : 1)
                                .deleteDisabled(true)
                            }
                        }
                        .onDelete { offsets in
                            guard let index = offsets.first, case .expense(let expense) = group.items[index] else { return }
                            deleting = expense
                        }
                    } header: {
                        HStack {
                            Text(dayTitle(group.day))
                            Spacer()
                            if group.spent != 0 {
                                Text(group.spent > 0 ? "− " + group.spent.asCurrency : "+ " + (-group.spent).asCurrency)
                                    .monospacedDigit()
                            }
                        }
                        .textCase(nil)
                    }
                }

                if hasBank, !isSearching, !filter.isOn, !isSelecting, let period, period.startDate <= .now {
                    fetchPeriodSection(period)
                }
            }
            .navigationTitle("Transactions")
            .refreshable {
                BankSync.syncNow(context: context)
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if isSelecting {
                        Button("Done") { stopSelecting() }
                            .fontWeight(.semibold)
                    } else {
                        filterMenu
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        showingAdd = true
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("Add a payment")
                }
            }
            .navigationDestination(isPresented: $showingImport) {
                TransactionImportView()
            }
            .searchable(text: $searchText, prompt: L("Name, category, note or amount"))
            .sheet(item: $editing) { expense in
                ExpenseFormView(expense: expense)
            }
            .sheet(item: $asking) { gap in
                ExpenseFormView(gap: gap)
            }
            .sheet(item: $sharing) { expense in
                SplitExpenseSheet(expense: expense)
            }
            .sheet(item: $editingIncoming) { payment in
                IncomingPaymentSheet(payment: payment)
            }
            .alert("Bank payments",
                   isPresented: Binding(get: { fetchResult != nil }, set: { if !$0 { fetchResult = nil } })) {
                Button("OK", role: .cancel) { fetchResult = nil }
            } message: {
                Text(fetchResult ?? "")
            }
            .transactionKindActions(for: $classifying)
            .deletePaymentDialog($deleting)
            .confirmationDialog("Remove imported fixed costs?", isPresented: $confirmRemoveFixed,
                                titleVisibility: .visible) {
                Button("Remove", role: .destructive) {
                    FixedCostMatcher.remove(importedFixed, context: context)
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("These bank payments belong to your fixed costs, which are already taken off at the start of the period.")
            }
            .safeAreaInset(edge: .bottom) {
                if isSelecting {
                    selectionBar(dayGroups)
                } else if !hasBank {
                    AddExpenseButton { showingAdd = true }
                }
            }
        }
    }

    /// Gets this period's payments from the bank (for a period before you connected, or to be sure
    /// nothing is missing). New ones show up above to check, in this same list.
    private func fetchPeriodSection(_ period: BudgetPeriod) -> some View {
        Section {
            Button {
                Task { await fetchPeriod(period) }
            } label: {
                HStack {
                    Label("Get this period's payments from your bank", systemImage: "arrow.down.circle")
                    Spacer()
                    if isFetchingPeriod {
                        ProgressView()
                    }
                }
            }
            .disabled(isFetchingPeriod)
            NavigationLink {
                BankReportView()
            } label: {
                Label("Missing a payment?", systemImage: "magnifyingglass")
            }
        } footer: {
            Text("Payments that aren't in the list yet appear at the top, to check. Fixed costs, planned payments and ATM withdrawals are left out.")
        }
    }

    private func fetchPeriod(_ period: BudgetPeriod) async {
        isFetchingPeriod = true
        defer { isFetchingPeriod = false }
        do {
            let added = try await BankSync.importPeriod(start: period.startDate, end: period.endDate, context: context)
            fetchResult = added == 0
                ? L("Nothing new to check: everything from your bank in this period is here.")
                : (added == 1 ? L("1 new payment") : L("\(added) new payments")) + L(" to check, at the top of the list.")
        } catch {
            fetchResult = error.localizedDescription
        }
    }

    /// With the year when it isn't this one.
    private func dayTitle(_ day: Date) -> String {
        Calendar.current.isDate(day, equalTo: .now, toGranularity: .year)
            ? day.dayTitle : day.formatted(.dateTime.day().month(.wide).year())
    }

    // MARK: Filter

    private var accounts: [String] {
        Array(Set(expenses.map(\.accountName)).subtracting([""])).sorted()
    }

    private var filterMenu: some View {
        Menu {
            Picker("Category", selection: $filter.category) {
                Text("All categories").tag(BudgetCategory?.none)
                ForEach(categories) { category in
                    Label(category.name, systemImage: category.icon).tag(BudgetCategory?.some(category))
                }
            }
            .pickerStyle(.menu)
            Picker("Paid from", selection: $filter.account) {
                Text("All accounts").tag("")
                ForEach(accounts, id: \.self) { Text($0).tag($0) }
                Text("Cash").tag(PaymentFilter.cash)
            }
            .pickerStyle(.menu)
            if filter.isOn {
                Button("Clear filter", systemImage: "xmark") { filter = PaymentFilter() }
            }
            Divider()
            Button("Select payments", systemImage: "checkmark.circle") {
                withAnimation(.budgetChange) { isSelecting = true }
            }
        } label: {
            Image(systemName: filter.isOn ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
        }
        .accessibilityLabel("Filter and select")
    }

    private func foundSection(_ groups: [DayGroup]) -> some View {
        Section {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    if filter.isOn {
                        Text(filter.title).fontWeight(.medium)
                    }
                    Text(foundText(groups))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                Spacer()
                if filter.isOn {
                    Button {
                        withAnimation(.budgetChange) { filter = PaymentFilter() }
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Clear filter")
                }
            }
        }
    }

    // MARK: Changing several at once

    private func stopSelecting() {
        withAnimation(.budgetChange) {
            isSelecting = false
            selected = []
        }
    }

    /// What's selected and still in view.
    private func selection(in groups: [DayGroup]) -> [Expense] {
        groups.flatMap(\.items).compactMap { item in
            if case .expense(let expense) = item, selected.contains(expense.persistentModelID) { return expense }
            return nil
        }
    }

    private func selectionBar(_ groups: [DayGroup]) -> some View {
        let chosen = selection(in: groups)
        return VStack(spacing: 10) {
            Text(chosen.isEmpty ? L("Tap the payments you want to change")
                 : L("\(chosen.count) selected · ") + chosen.reduce(Decimal(0)) { $0 + $1.money }.asCurrency)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .monospacedDigit()
            HStack(spacing: 12) {
                Menu {
                    ForEach(categories) { category in
                        Button {
                            PaymentActions.setCategory(category, for: chosen, context: context)
                            stopSelecting()
                        } label: {
                            Label(category.name, systemImage: category.icon)
                        }
                    }
                } label: {
                    Label("Category", systemImage: "tag")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                Button(role: .destructive) {
                    PaymentActions.delete(chosen, context: context)
                    stopSelecting()
                } label: {
                    Label("Delete", systemImage: "trash")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
            .controlSize(.large)
            .disabled(chosen.isEmpty)
        }
        .padding(.horizontal)
        .padding(.vertical, 10)
        .background(.bar)
    }

    private func toggle(_ expense: Expense) {
        let id = expense.persistentModelID
        if selected.contains(id) { selected.remove(id) } else { selected.insert(id) }
        Haptics.selection()
    }

    private func row(for expense: Expense) -> some View {
        let isSelected = selected.contains(expense.persistentModelID)
        return Button {
            if isSelecting { toggle(expense) } else { editing = expense }
        } label: {
            HStack(spacing: 12) {
                if isSelecting {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                        .accessibilityLabel(isSelected ? "Selected" : "Not selected")
                }
                ExpenseRow(expense: expense)
            }
        }
        .buttonStyle(.plain)
        .deleteDisabled(isSelecting)
        .swipeActions(edge: .leading) {
            Button {
                sharing = expense
            } label: {
                Label("Shared", systemImage: "person.2")
            }
            .tint(.green)
            if expense.source == "bank" {
                Button {
                    classifying = expense
                } label: {
                    Label("What is it?", systemImage: "questionmark.circle")
                }
                .tint(.blue)
            }
        }
    }
}

/// Which payments are shown in Transactions.
struct PaymentFilter: Equatable {
    static let cash = "|cash"

    var category: BudgetCategory?
    /// An account's name, `cash`, or empty for all.
    var account = ""

    var isOn: Bool { category != nil || !account.isEmpty }

    var title: String {
        [category?.name, account == Self.cash ? L("Cash") : account]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    func allows(_ expense: Expense) -> Bool {
        if let category, expense.counted(in: category) == nil { return false }
        if account == Self.cash { return expense.isCash }
        return account.isEmpty || expense.accountName == account
    }

    func allows(_ payment: IncomingPayment) -> Bool {
        category == nil && (account.isEmpty || payment.accountName == account)
    }
}
