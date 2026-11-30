import SwiftUI
import SwiftData

struct ExpensesView: View {
    @Binding var showingAdd: Bool

    @Environment(\.modelContext) private var context
    @Query(sort: \Expense.date, order: .reverse) private var expenses: [Expense]
    @Query(sort: \BudgetPeriod.startDate) private var periods: [BudgetPeriod]
    @State private var selectedPeriodID: PersistentIdentifier?
    @State private var editing: Expense?
    @State private var searchText = ""
    @State private var showingImport = false
    @State private var markingFixed: Expense?
    @State private var linkingPlanned: Expense?
    @Query(filter: #Predicate<PlannedPayment> { $0.isPaid == false }) private var openPlanned: [PlannedPayment]
    @State private var confirmRemoveFixed = false
    @Query private var bankConnections: [BankConnection]
    @Query(filter: #Predicate<Expense> { $0.needsReview == true }) private var toReview: [Expense]

    private struct DayGroup: Identifiable {
        let day: Date
        let items: [Expense]
        var id: Date { day }
        var total: Double { items.reduce(0) { $0 + $1.amount } }
    }

    private func groups(for period: BudgetPeriod?) -> [DayGroup] {
        guard let period else { return [] }
        let query = searchText.trimmingCharacters(in: .whitespaces)
        let filtered = expenses.filter { expense in
            guard period.contains(expense.date) else { return false }
            guard !query.isEmpty else { return true }
            return expense.note.localizedCaseInsensitiveContains(query)
                || (expense.category?.name.localizedCaseInsensitiveContains(query) ?? false)
        }
        let grouped = Dictionary(grouping: filtered) { Calendar.current.startOfDay(for: $0.date) }
        return grouped
            .map { DayGroup(day: $0.key, items: $0.value.sorted { $0.date > $1.date }) }
            .sorted { $0.day > $1.day }
    }

    private var emptyTitle: String {
        searchText.isEmpty ? "No expenses" : "No results"
    }

    private var emptyMessage: String {
        searchText.isEmpty
            ? "There are no expenses in this period yet."
            : "Try a different search term."
    }

    private func fixedBannerTitle(_ count: Int) -> String {
        count == 1 ? "1 imported expense is a fixed cost" : "\(count) imported expenses are fixed costs"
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

                if !toReview.isEmpty {
                    Section {
                        ReviewBanner(count: toReview.count)
                    }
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
                        Text("Fixed costs are already deducted from your period, so these would be counted twice.")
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
                        ForEach(group.items) { expense in
                            Button {
                                editing = expense
                            } label: {
                                ExpenseRow(expense: expense)
                            }
                            .buttonStyle(.plain)
                            .swipeActions(edge: .leading) {
                                if expense.source == "bank" {
                                    Button {
                                        markingFixed = expense
                                    } label: {
                                        Label("Fixed cost", systemImage: "pin")
                                    }
                                    .tint(.blue)
                                    if !openPlanned.isEmpty {
                                        Button {
                                            linkingPlanned = expense
                                        } label: {
                                            Label("Planned", systemImage: "calendar")
                                        }
                                        .tint(.purple)
                                    }
                                    Button {
                                        CashWallet.convertToWithdrawal(expense, context: context)
                                    } label: {
                                        Label("To cash", systemImage: "banknote")
                                    }
                                    .tint(.green)
                                }
                            }
                            .contextMenu {
                                if expense.source == "bank" {
                                    Button {
                                        markingFixed = expense
                                    } label: {
                                        Label("This is a fixed cost", systemImage: "pin")
                                    }
                                    if !openPlanned.isEmpty {
                                        Button {
                                            linkingPlanned = expense
                                        } label: {
                                            Label("This is a planned payment", systemImage: "calendar")
                                        }
                                    }
                                    Button {
                                        CashWallet.convertToWithdrawal(expense, context: context)
                                    } label: {
                                        Label("This is an ATM withdrawal", systemImage: "banknote")
                                    }
                                }
                            }
                        }
                        .onDelete { offsets in
                            for index in offsets {
                                context.delete(group.items[index])
                            }
                        }
                    } header: {
                        HStack {
                            Text(group.day.dayTitle)
                            Spacer()
                            Text(group.total.asCurrency).monospacedDigit()
                        }
                        .textCase(nil)
                    }
                }
            }
            .navigationTitle("Expenses")
            .refreshable {
                await BankSync.syncIfNeeded(context: context, force: true)
            }
            .toolbar {
                if bankConnections.contains(where: { $0.isValid }) {
                    ToolbarItem(placement: .primaryAction) {
                        Button {
                            showingImport = true
                        } label: {
                            Label("Import from bank", systemImage: "square.and.arrow.down")
                        }
                    }
                }
            }
            .navigationDestination(isPresented: $showingImport) {
                TransactionImportView()
            }
            .searchable(text: $searchText, prompt: "Search notes or categories")
            .sheet(item: $editing) { expense in
                ExpenseFormView(expense: expense)
            }
            .sheet(item: $markingFixed) { expense in
                MarkFixedCostView(expense: expense)
            }
            .sheet(item: $linkingPlanned) { expense in
                LinkPlannedPaymentView(expense: expense)
            }
            .confirmationDialog("Remove imported fixed costs?", isPresented: $confirmRemoveFixed,
                                titleVisibility: .visible) {
                Button("Remove", role: .destructive) {
                    FixedCostMatcher.remove(importedFixed, context: context)
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("These bank payments belong to your fixed costs, which are already deducted from your period.")
            }
            .safeAreaInset(edge: .bottom) {
                AddExpenseButton { showingAdd = true }
            }
        }
    }
}
