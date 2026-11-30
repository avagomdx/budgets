import SwiftUI
import SwiftData

/// One block per period: income, fixed costs, spent and what was left. Opened from the Plan tab.
struct HistoryView: View {
    @Query(sort: \BudgetPeriod.startDate) private var periods: [BudgetPeriod]
    @Query private var expenses: [Expense]
    /// Not used directly; makes the list update when planned payments change.
    @Query private var plannedPayments: [PlannedPayment]

    private struct Block: Identifiable {
        let period: BudgetPeriod
        let carried: Decimal
        let spent: Decimal
        var id: PersistentIdentifier { period.persistentModelID }
        var result: Decimal { period.availableToSpend - spent }
        var left: Decimal { carried + result }
    }

    /// Newest first, with what each period carried over from the ones before it.
    private var blocks: [Block] {
        var carry: Decimal = 0
        var result: [Block] = []
        for period in periods {
            let spent = PeriodManager.spent(in: period, expenses: expenses)
            let block = Block(period: period, carried: carry, spent: spent)
            result.append(block)
            carry = block.left
        }
        return result.reversed()
    }

    private func leftTitle(for period: BudgetPeriod) -> String {
        if period.isUpcoming { return "Left to spend (planned)" }
        return period.isCurrent ? "Left so far" : "Left over"
    }

    var body: some View {
        List {
            if periods.isEmpty {
                ContentUnavailableView("No history yet", systemImage: "clock",
                                       description: Text("Your pay periods will show up here."))
                    .listRowBackground(Color.clear)
            }

            ForEach(blocks) { block in
                section(for: block)
            }
        }
        .navigationTitle("All periods")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func section(for block: Block) -> some View {
        let period = block.period
        return Section {
            if block.carried != 0 {
                AmountRow(title: "From last period", amount: block.carried)
            }
            AmountRow(title: "Income", amount: period.totalIncome, sign: "+ ")
            AmountRow(title: "Fixed costs", subtitle: savingsNote(for: period),
                      amount: period.totalFixedCosts, sign: "− ")
            if period.totalPlanned > 0 {
                AmountRow(title: "Planned payments", amount: period.totalPlanned, sign: "− ")
            }
            AmountRow(title: "Spent", amount: block.spent, sign: "− ")
            AmountRow(title: leftTitle(for: period), amount: block.left,
                      color: block.left < 0 ? Color.red : Color.primary)
                .fontWeight(.semibold)
            if !period.isCurrent && !period.isUpcoming {
                AmountRow(title: "This period on its own",
                          subtitle: "Income minus everything that went out",
                          amount: block.result,
                          color: block.result < 0 ? Color.red : Color.green)
            }
        } header: {
            HStack {
                Text(AppFormat.periodTitle(start: period.startDate, lastDay: period.lastDay))
                Spacer()
                if period.isCurrent {
                    Text("Current")
                } else if period.isUpcoming {
                    Text("Upcoming")
                }
            }
        }
    }

    private func savingsNote(for period: BudgetPeriod) -> String? {
        period.totalSavings > 0 ? "incl. " + period.totalSavings.asCurrency + " savings" : nil
    }
}
