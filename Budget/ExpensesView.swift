import SwiftUI
import SwiftData

/// The Transactions tab: new bank payments to check at the top, then everything in the period by day.
/// With a bank connected, typing in an expense is only for what the bank doesn't show (like cash).
struct ExpensesView: View {
    @Binding var showingAdd: Bool

    @Environment(\.modelContext) private var context
    @Query(sort: \Expense.date, order: .reverse) private var expenses: [Expense]
    @Query(sort: \BudgetPeriod.startDate) private var periods: [BudgetPeriod]
    @Query private var bankConnections: [BankConnection]
    @State private var selectedPeriodID: PersistentIdentifier?
    @State private var editing: Expense?
    @State private var searchText = ""
    @State private var showingImport = false
    @State private var classifying: Expense?
    @State private var confirmRemoveFixed = false

    private var hasBank: Bool {
        bankConnections.contains { $0.isValid }
    }

    private struct DayGroup: Identifiable {
        let day: Date
        let items: [Expense]
        var id: Date { day }
        var total: Double { items.reduce(0) { $0 + $1.amount } }
    }

    /// Checked transactions only; the ones to check are in their own section.
    private func groups(for period: BudgetPeriod?) -> [DayGroup] {
        guard let period else { return [] }
        let query = searchText.trimmingCharacters(in: .whitespaces)
        let filtered = expenses.filter { expense in
            guard period.contains(expense.date), !expense.needsReview else { return false }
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
                    ToCheckSection(classifying: $classifying)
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
                        Text("Fixed costs are already taken off at the start of the period, so these would be counted twice. Tap to remove them.")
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
                            row(for: expense)
                        }
                        .onDelete { offsets in
                            for index in offsets {
                                let expense = group.items[index]
                                BankSync.dismiss(externalID: expense.externalID)
                                context.delete(expense)
                            }
                            try? context.save()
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
            .navigationTitle("Transactions")
            .refreshable {
                await BankSync.syncIfNeeded(context: context, force: true)
            }
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button {
                            showingAdd = true
                        } label: {
                            Label(hasBank ? "Add an expense by hand" : "Add an expense", systemImage: "square.and.pencil")
                        }
                        if hasBank {
                            Button {
                                showingImport = true
                            } label: {
                                Label("Import older bank payments", systemImage: "square.and.arrow.down")
                            }
                        }
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("Add")
                }
            }
            .navigationDestination(isPresented: $showingImport) {
                TransactionImportView()
            }
            .searchable(text: $searchText, prompt: "Search names or categories")
            .sheet(item: $editing) { expense in
                ExpenseFormView(expense: expense)
            }
            .transactionKindActions(for: $classifying)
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

    private func row(for expense: Expense) -> some View {
        Button {
            editing = expense
        } label: {
            ExpenseRow(expense: expense)
        }
        .buttonStyle(.plain)
        .swipeActions(edge: .leading) {
            if expense.source == "bank" {
                Button {
                    classifying = expense
                } label: {
                    Label("What is this?", systemImage: "questionmark.circle")
                }
                .tint(.blue)
            }
        }
    }
}
