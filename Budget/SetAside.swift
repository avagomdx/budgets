import SwiftUI
import SwiftData

/// Money that's on your account but already has a purpose: yearly costs you spread, and savings
/// goals. It isn't yours to spend, so it comes off what's left at payday.
@MainActor
enum SetAside {
    struct Item: Identifiable, Equatable {
        let id: String
        let name: String
        let icon: String
        let amount: Decimal
        let detail: String
        let isGoal: Bool
        var isTrip = false
    }

    static func items(current: BudgetPeriod, periods: [BudgetPeriod], templates: [FixedCostTemplate],
                      goals: [SavingsGoal], hasBank: Bool, trips: [TripBudget] = [], expenses: [Expense] = [],
                      now: Date = .now) -> [Item] {
        costs(current: current, periods: periods, templates: templates, hasBank: hasBank, now: now)
            + goals.compactMap { goal -> Item? in
                let amount = kept(for: goal, current: current, periods: periods, templates: templates,
                                  hasBank: hasBank, now: now)
                guard amount > 0 else { return nil }
                return Item(id: "goal-\(goal.persistentModelID.hashValue)", name: goal.name, icon: goal.icon,
                            amount: amount, detail: L("Savings goal"), isGoal: true)
            }
            + Trips.reserved(trips, until: current.endDate, expenses: expenses, now: now).map {
                Item(id: "trip-" + $0.trip.key, name: $0.trip.name, icon: $0.trip.icon, amount: $0.amount,
                     detail: $0.trip.dates, isGoal: false, isTrip: true)
            }
    }

    /// What earlier periods put aside for a spread cost since it was last charged. This period's part
    /// isn't in here: that's in "Still going out". In the period it's charged, the rest of the whole
    /// amount is, also when there wasn't enough time to put it all aside.
    static func costs(current: BudgetPeriod, periods: [BudgetPeriod], templates: [FixedCostTemplate],
                      hasBank: Bool, now: Date = .now) -> [Item] {
        let calendar = Calendar.current
        return templates.compactMap { template -> Item? in
            guard template.mode == .spread, template.frequency == .yearly || template.frequency == .quarterly,
                  let cost = (current.fixedCosts ?? []).first(where: { $0.templateKey == template.key }) else { return nil }
            let left = max(0, template.money - cost.money)

            if let due = template.spec.chargeDates(from: current.startDate, to: current.endDate).first {
                let isPaid = FixedCostStatus.stillToPay(cost, templates: templates, hasBank: hasBank, now: now) <= 0
                guard !isPaid, left > 0 else { return nil }
                return Item(id: template.key, name: template.name, icon: "calendar", amount: left,
                            detail: L("Charged \(due.shortDayTitle), \(template.money.asCurrency) in total"), isGoal: false)
            }

            let yearAgo = calendar.date(byAdding: .month, value: -13, to: current.startDate) ?? current.startDate
            let lastCharge = template.spec.chargeDates(from: yearAgo, to: current.startDate).last ?? .distantPast
            var earlier: Decimal = 0
            for period in periods where period.startDate > lastCharge && period.endDate <= current.startDate {
                // Ticked off as paid: you already moved that part away.
                for part in period.fixedCosts ?? [] where part.templateKey == template.key && !part.markedPaid && part.paidMoney == 0 {
                    earlier += part.money
                }
            }
            let amount = min(earlier, left)
            guard amount > 0 else { return nil }
            let twoYears = calendar.date(byAdding: .month, value: 13, to: current.endDate) ?? current.endDate
            let next = template.spec.chargeDates(from: current.endDate, to: twoYears).first
            let bill: String = next?.formatted(.dateTime.day().month(.wide)) ?? L("the next bill")
            return Item(id: template.key, name: template.name, icon: "calendar", amount: amount,
                        detail: L("For \(bill), \(template.money.asCurrency) in total"), isGoal: false)
        }
    }

    /// What a goal keeps on the accounts that count on Home.
    static func kept(for goal: SavingsGoal, current: BudgetPeriod, periods: [BudgetPeriod],
                     templates: [FixedCostTemplate], hasBank: Bool, now: Date = .now) -> Decimal {
        guard goal.place == .counted else { return 0 }
        var amount = GoalMath.progress(of: goal, periods: periods)
        // This period's savings that still have to go out are already in "Still going out".
        if !goal.linkedSavingsKey.isEmpty,
           let cost = (current.fixedCosts ?? []).first(where: { $0.templateKey == goal.linkedSavingsKey }) {
            amount -= FixedCostStatus.stillToPay(cost, templates: templates, hasBank: hasBank, now: now)
        }
        return max(0, amount)
    }
}

/// What's set aside, and for what.
struct SetAsideView: View {
    let period: BudgetPeriod

    @Query(sort: \BudgetPeriod.startDate) private var periods: [BudgetPeriod]
    @Query(sort: \FixedCostTemplate.sortOrder) private var templates: [FixedCostTemplate]
    @Query(sort: \SavingsGoal.createdAt) private var goals: [SavingsGoal]
    @Query private var connections: [BankConnection]
    @Query private var trips: [TripBudget]
    @Query private var expenses: [Expense]

    var body: some View {
        let items = SetAside.items(current: period, periods: periods, templates: templates, goals: goals,
                                   hasBank: connections.contains { $0.isValid }, trips: trips, expenses: expenses)
        let costs = items.filter { !$0.isGoal && !$0.isTrip }
        let saved = items.filter(\.isGoal)
        List {
            Section {
                AmountHeader(title: L("Set aside"), amount: items.reduce(0) { $0 + $1.amount },
                             note: L("On your accounts, but not to spend"))
            }
            if !costs.isEmpty {
                Section {
                    ForEach(costs) { row($0) }
                } header: {
                    Text("Costs you spread")
                } footer: {
                    Text("What you put aside in earlier periods for bills that come once a quarter or once a year. This period's part is in \"Still going out\".")
                }
            }
            let kept = items.filter(\.isTrip)
            if !kept.isEmpty {
                Section {
                    ForEach(kept) { row($0) }
                    NavigationLink("All trips and projects") { TripsView() }
                } header: {
                    Text("Trips and projects")
                } footer: {
                    Text("What's left of their budgets.")
                }
            }
            if !saved.isEmpty {
                Section {
                    ForEach(saved) { row($0) }
                    NavigationLink("All savings goals") { GoalsView() }
                } header: {
                    Text("Savings goals")
                } footer: {
                    Text("Goals whose money is on an account that counts on Home.")
                }
            }
        }
        .navigationTitle("Set aside")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func row(_ item: SetAside.Item) -> some View {
        HStack(spacing: 12) {
            CategoryIcon(icon: item.icon, color: item.isGoal ? .accentColor : .indigo)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name)
                Text(item.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            AmountText(amount: item.amount)
        }
        .accessibilityElement(children: .combine)
    }
}
