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
    @State private var selectedPeriodID: PersistentIdentifier?
    @State private var editing: Expense?
    @State private var searchText = ""
    @State private var showingImport = false
    @State private var classifying: Expense?
    @State private var confirmRemoveFixed = false
    @State private var deleting: Expense?
    @State private var editingIncoming: IncomingPayment?
    @State private var sharing: Expense?
    @State private var isFetchingPeriod = false
    @State private var fetchResult: String?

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

    /// Checked transactions only; the ones to check are in their own sections.
    private func groups(for period: BudgetPeriod?) -> [DayGroup] {
        guard let period else { return [] }
        let query = searchText.trimmingCharacters(in: .whitespaces)
        func matches(_ text: String, _ category: String?) -> Bool {
            query.isEmpty || text.localizedCaseInsensitiveContains(query)
                || (category?.localizedCaseInsensitiveContains(query) ?? false)
        }
        // A refund is shown as the money that came in, not a second time as an expense.
        let outgoing = expenses.filter {
            period.contains($0.date) && !$0.needsReview && $0.source != "refund"
                && matches($0.note, $0.categoryText)
        }
        let coming = incoming.filter {
            period.contains($0.date) && !$0.needsCheck && matches($0.name, $0.kindText)
        }
        let items = outgoing.map(Item.expense) + coming.map(Item.incoming)
        let grouped = Dictionary(grouping: items) { Calendar.current.startOfDay(for: $0.date) }
        return grouped
            .map { DayGroup(day: $0.key, items: $0.value.sorted { $0.date > $1.date }) }
            .sorted { $0.day > $1.day }
    }

    private var emptyTitle: String {
        searchText.isEmpty ? "No transactions" : "No results"
    }

    private var emptyMessage: String {
        if !searchText.isEmpty { return "Try a different search term." }
        return hasBank
            ? "Payments from your bank show up here. Pull down to check for new ones."
            : "There are no expenses in this period yet."
    }

    private func fixedBannerTitle(_ count: Int) -> String {
        count == 1 ? "1 imported payment is a fixed cost" : "\(count) imported payments are fixed costs"
    }

    var body: some View {
        let period = PeriodManager.resolve(selectedPeriodID, in: periods)
        let dayGroups = groups(for: period)
        let importedFixed = FixedCostMatcher.importedFixedCosts(in: expenses,
                                                                 keys: FixedCostMatcher.fixedKeys(context: context))

        NavigationStack {
            List {
                Section {
                    PeriodSwitcher(periods: periods, selectedID: $selectedPeriodID)
                }

                if searchText.isEmpty {
                    ToCheckSection(classifying: $classifying, editing: $editing, sharing: $sharing)
                    IncomingToCheckSection(editing: $editingIncoming)
                }

                if !importedFixed.isEmpty {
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
                        systemImage: searchText.isEmpty ? "tray" : "magnifyingglass",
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
                                    editingIncoming = payment
                                } label: {
                                    IncomingRow(payment: payment)
                                }
                                .buttonStyle(.plain)
                                .deleteDisabled(true)
                            }
                        }
                        .onDelete { offsets in
                            guard let index = offsets.first, case .expense(let expense) = group.items[index] else { return }
                            deleting = expense
                        }
                    } header: {
                        HStack {
                            Text(group.day.dayTitle)
                            Spacer()
                            if group.spent != 0 {
                                Text(group.spent > 0 ? "− " + group.spent.asCurrency : "+ " + (-group.spent).asCurrency)
                                    .monospacedDigit()
                            }
                        }
                        .textCase(nil)
                    }
                }

                if hasBank, searchText.isEmpty, let period, period.startDate <= .now {
                    fetchPeriodSection(period)
                }
            }
            .navigationTitle("Transactions")
            .refreshable {
                BankSync.syncNow(context: context)
            }
            .toolbar {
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
            .searchable(text: $searchText, prompt: "Search names or categories")
            .sheet(item: $editing) { expense in
                ExpenseFormView(expense: expense)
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
                if !hasBank {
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
                ? "Everything from your bank in this period is already here."
                : (added == 1 ? "1 new payment" : "\(added) new payments") + " to check, at the top of the list."
        } catch {
            fetchResult = error.localizedDescription
        }
    }

    private func row(for expense: Expense) -> some View {
        Button {
            editing = expense
        } label: {
            ExpenseRow(expense: expense)
        }
        .buttonStyle(.plain)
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
