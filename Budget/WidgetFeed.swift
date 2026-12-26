import SwiftData
import UIKit
import WidgetKit

/// Gives the widget the numbers of Home.
@MainActor
enum WidgetFeed {
    private static var pending: Task<Void, Never>?
    private static var last: WidgetData?

    /// After any change; several in a row are written once.
    static func dataChanged() {
        guard WidgetData.isAvailable else { return }
        pending?.cancel()
        pending = Task {
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            update(context: BudgetApp.container.mainContext)
        }
    }

    static func update(context: ModelContext) {
        guard WidgetData.isAvailable, StoreSafety.openError == nil else { return }
        let data = make(context: context)
        // Only when it shows something else: iOS allows a limited number of refreshes a day.
        guard data.map(comparable) != last else { return }
        last = data.map(comparable)
        if let data {
            _ = data.save()
        } else {
            WidgetData.delete()
        }
        WidgetCenter.shared.reloadAllTimelines()
    }

    private static func comparable(_ data: WidgetData) -> WidgetData {
        WidgetData(title: data.title, amount: data.amount, isShort: data.isShort, perDay: data.perDay,
                   periodStart: data.periodStart, payday: data.payday, budgets: data.budgets, updated: data.payday)
    }

    static func make(context: ModelContext, now: Date = .now) -> WidgetData? {
        guard let (period, _, numbers) = SurvivalNumbers.load(context: context) else { return nil }
        let expenses = (try? context.fetch(FetchDescriptor<Expense>())) ?? []
        let categories = (try? context.fetch(FetchDescriptor<BudgetCategory>(sortBy: [SortDescriptor(\.sortOrder)]))) ?? []
        let connections = (try? context.fetch(FetchDescriptor<BankConnection>())) ?? []
        let days = max(PeriodManager.daysLeft(in: period), 1)

        // The same choice as on Home. Without your real money: what's left of your income.
        let usesBudgets = (UserDefaults.standard.object(forKey: HomeAssistant.homeUsesBudgetsKey) as? Bool ?? true)
            && period.totalBudgets > 0
        let isKnown = Money.isKnown(connections: connections)
        let left: Decimal = isKnown ? numbers.leftAtPayday(useBudgets: usesBudgets)
            : PeriodManager.leftToSpend(in: period, expenses: expenses)
        let free: Decimal = isKnown ? numbers.spendable(usesBudgets: usesBudgets) : max(left, 0)

        let budgets: [WidgetData.Budget] = categories.compactMap { category in
            let budget = period.budget(for: category)
            guard budget > 0 else { return nil }
            let spent = PeriodManager.spent(in: period, category: category, expenses: expenses)
            let rest = budget - spent
            var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
            UIColor(category.color).getRed(&red, green: &green, blue: &blue, alpha: &alpha)
            return WidgetData.Budget(name: category.name, icon: category.icon,
                                     red: Double(red), green: Double(green), blue: Double(blue),
                                     text: rest < 0 ? L("\((-rest).asCurrency) over") : L("\(rest.asCurrency) left"),
                                     fraction: spent.fraction(of: budget), isOver: rest < 0)
        }
        let title: String = left < 0 ? L("Short at payday") : (isKnown ? L("Left at payday") : L("Left to spend"))
        return WidgetData(title: title, amount: abs(left).asCurrency, isShort: left < 0,
                          perDay: free > 0 ? (free / Decimal(days)).roundedToCents.asCurrency : nil,
                          periodStart: period.startDate, payday: period.endDate,
                          budgets: Array(budgets.prefix(3)), updated: now)
    }
}
