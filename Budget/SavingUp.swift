import SwiftData
import SwiftUI

/// Savings that keep themselves up to date: transfers to a savings account, and what's left at payday.
@MainActor
enum Saving {
    /// The goal that gets what's left at every payday (empty = it stays yours to spend).
    static let leftoverGoalKey = "leftoverGoalKey"

    /// Goals from before they had a key.
    static func fillKeys(context: ModelContext) {
        let goals = ((try? context.fetch(FetchDescriptor<SavingsGoal>())) ?? []).filter { $0.key.isEmpty }
        guard !goals.isEmpty else { return }
        for goal in goals { goal.key = UUID().uuidString }
        context.saveOrReport()
    }

    /// Adds money that went to a goal: once per bank payment, and as savings in its period, so it
    /// isn't left to spend.
    @discardableResult
    static func deposit(_ amount: Decimal, into goal: SavingsGoal, date: Date, id: String = "", hasMoved: Bool,
                        note: String, context: ModelContext) -> PeriodFixedCost? {
        if !id.isEmpty {
            guard !goal.countedIDList.contains(id) else { return nil }
            goal.countedIDs += (goal.countedIDs.isEmpty ? "" : "\n") + id
        }
        // A followed account already shows it in its balance.
        if goal.accountUID.isEmpty { goal.saved += amount }
        let periods = (try? context.fetch(FetchDescriptor<BudgetPeriod>())) ?? []
        guard let period = periods.first(where: { $0.contains(date) }) else { return nil }
        let order = ((period.fixedCosts ?? []).map(\.sortOrder).max() ?? 0) + 1
        let cost = PeriodFixedCost(name: L("To ") + goal.name, amount: amount, isSavings: true, sortOrder: order,
                                   templateKey: "", detail: note)
        context.insert(cost)
        cost.period = period
        cost.markedPaid = hasMoved
        if !id.isEmpty { cost.recordPayment(id: id, amount: amount) }
        return cost
    }

    /// At every sync: payments to a payee you linked to a goal.
    static func record(_ transactions: [FetchedTransaction], context: ModelContext) {
        let goals = ((try? context.fetch(FetchDescriptor<SavingsGoal>())) ?? []).filter { !$0.transferKeyList.isEmpty }
        guard !goals.isEmpty else { return }
        for transaction in transactions where transaction.isDebit && !transaction.isPending && !transaction.isNameless {
            guard let goal = goals.first(where: { $0.transferKeyList.contains(transaction.merchantKey) }),
                  transaction.date >= Calendar.current.startOfDay(for: goal.transfersSince ?? .now) else { continue }
            deposit(transaction.amount, into: goal, date: transaction.date, id: transaction.id, hasMoved: true,
                    note: L("From your bank"), context: context)
        }
        context.saveOrReport()
    }

    /// Payments to this payee count for the goal from now on.
    static func link(_ key: String, to goal: SavingsGoal) {
        guard !key.isEmpty, key != MerchantKey.namelessKey, !goal.transferKeyList.contains(key) else { return }
        goal.transferKeys += (goal.transferKeys.isEmpty ? "" : "\n") + key
        if goal.transfersSince == nil { goal.transfersSince = Calendar.current.startOfDay(for: .now) }
    }

    /// "This payment is money I'm saving": it moves to the goal, together with others to the same
    /// payee you still had to check.
    static func convert(_ expense: Expense, to goal: SavingsGoal, context: ModelContext) {
        let key = MerchantKey.make(expense.note)
        var items = [expense]
        if !key.isEmpty {
            link(key, to: goal)
            let all = (try? context.fetch(FetchDescriptor<Expense>(predicate: #Predicate { $0.needsReview == true }))) ?? []
            items += all.filter { $0 !== expense && $0.source == "bank" && MerchantKey.make($0.note) == key }
        }
        let total = items.reduce(Decimal(0)) { $0 + $1.money }
        for item in items {
            deposit(item.money, into: goal, date: item.date, id: item.pendingInfo?.id ?? item.externalID, hasMoved: true,
                    note: L("From your bank"), context: context)
            BankSync.dismiss(item)
            context.delete(item)
        }
        context.saveOrReport()
        Haptics.success()
        Toast.shared.show(L("\(total.asCurrency) to \(goal.name)"), icon: goal.icon)
    }

    /// What was left at payday goes to a goal: it's savings in this period.
    static func moveLeftover(_ amount: Decimal, to goal: SavingsGoal, in period: BudgetPeriod, context: ModelContext) {
        guard amount > 0 else { return }
        // Money that stays on an account that counts doesn't have to be transferred.
        deposit(amount, into: goal, date: period.startDate, hasMoved: goal.place == .counted,
                note: L("Left over from last period"), context: context)
        context.saveOrReport()
    }
}

/// Which goal a payment was for.
struct ChooseGoalView: View {
    let expense: Expense

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Query(sort: \SavingsGoal.createdAt) private var goals: [SavingsGoal]
    @Query(sort: \BudgetPeriod.startDate) private var periods: [BudgetPeriod]
    @State private var adding = false
    private let title: String
    private let isNameless: Bool

    init(expense: Expense) {
        self.expense = expense
        title = expense.title
        isNameless = MerchantKey.make(expense.note).isEmpty
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(goals) { goal in
                        Button {
                            dismiss()
                            Saving.convert(expense, to: goal, context: context)
                        } label: {
                            GoalRow(goal: goal, progress: GoalMath.progress(of: goal, periods: periods), isCompact: true)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    Button {
                        adding = true
                    } label: {
                        Label("New savings goal", systemImage: "plus")
                    }
                } header: {
                    Text("What are you saving for?")
                } footer: {
                    Text(isNameless ? "It counts as savings instead of spending."
                         : "It counts as savings instead of spending. Later payments to \(title) are added by themselves.")
                }
            }
            .navigationTitle("Money you save")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
            .sheet(isPresented: $adding) { GoalEditView(goal: nil) }
        }
    }
}

/// Your goals on Home, small.
struct GoalsHomeSection: View {
    @Query(sort: \SavingsGoal.createdAt) private var goals: [SavingsGoal]
    @Query(sort: \BudgetPeriod.startDate) private var periods: [BudgetPeriod]

    var body: some View {
        // Reached goals only make Home longer.
        let open = goals.map { (goal: $0, progress: GoalMath.progress(of: $0, periods: periods)) }
            .filter { $0.progress < $0.goal.target }
        if !open.isEmpty {
            Section {
                ForEach(open.prefix(3), id: \.goal.persistentModelID) { item in
                    NavigationLink {
                        GoalsView()
                    } label: {
                        GoalRow(goal: item.goal, progress: item.progress, isCompact: true)
                    }
                }
            } header: {
                Text("Savings goals")
            }
        }
    }
}

/// Trips and projects that are on now, on Home.
struct TripsHomeSection: View {
    @Query private var trips: [TripBudget]
    @Query private var expenses: [Expense]

    var body: some View {
        let active = Trips.active(trips)
        if !active.isEmpty {
            Section {
                ForEach(active) { trip in
                    NavigationLink {
                        TripDetailView(trip: trip)
                    } label: {
                        TripRow(trip: trip, spent: Trips.spent(trip, expenses: expenses))
                    }
                }
            } header: {
                Text("Trips and projects")
            }
        }
    }
}
