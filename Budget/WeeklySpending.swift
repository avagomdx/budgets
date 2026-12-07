import Foundation
import SwiftData

/// What you spend per week in a category: this week (Monday to Sunday), your average over the
/// weeks before, and your budget turned into a week.
@MainActor
enum WeeklySpending {
    /// How many finished weeks the average looks back on.
    static let averageWeeks = 8
    /// At least this many finished weeks with complete numbers before an average is shown.
    static let minimumWeeks = 2

    struct Numbers: Equatable {
        /// Spent from Monday until now.
        let thisWeek: Decimal
        /// Average of the finished weeks the app has all payments of; nil when there are too few.
        let average: Decimal?
        /// The period's budget spread over its days, times 7; nil without a budget.
        let weeklyBudget: Decimal?
    }

    /// Weeks run from Monday to Sunday, whatever the region's first weekday is.
    nonisolated static var calendar: Calendar {
        var calendar = Calendar.current
        calendar.firstWeekday = 2
        calendar.minimumDaysInFirstWeek = 4
        return calendar
    }

    /// This week first, then the `averageWeeks` weeks before it (newest first).
    static func weeks(now: Date = .now, calendar: Calendar = calendar) -> [SpendingAnalysis.Range] {
        let thisMonday = calendar.dateInterval(of: .weekOfYear, for: now)?.start ?? calendar.startOfDay(for: now)
        return (0...averageWeeks).compactMap { back in
            guard let start = calendar.date(byAdding: .weekOfYear, value: -back, to: thisMonday),
                  let end = calendar.date(byAdding: .weekOfYear, value: 1, to: start) else { return nil }
            return SpendingAnalysis.Range(start: start, end: end, isCurrent: back == 0)
        }
    }

    /// A period's budget for one week: 400 over a 30-day period → 93,33.
    nonisolated static func weeklyBudget(_ budget: Decimal, periodDays: Int) -> Decimal? {
        guard budget > 0, periodDays > 0 else { return nil }
        return (budget * 7 / Decimal(periodDays)).roundedToCents
    }

    /// The average of the weeks given; nil with fewer than `minimumWeeks`.
    nonisolated static func average(_ totals: [Decimal]) -> Decimal? {
        guard totals.count >= minimumWeeks else { return nil }
        return (totals.reduce(0, +) / Decimal(totals.count)).roundedToCents
    }

    /// The numbers for every category with a budget or spending, keyed by category.
    static func make(period: BudgetPeriod, categories: [BudgetCategory], data: SpendingAnalysis.Inputs,
                     now: Date = .now) -> [PersistentIdentifier: Numbers] {
        let weeks = weeks(now: now)
        guard let current = weeks.first else { return [:] }
        let thisWeek = SpendingAnalysis.entries(in: current, data: data)
        // Only finished weeks the app has all payments of (from your bank's history or your own entries).
        let earlier = weeks.dropFirst().filter { week in
            guard let coveredFrom = data.coveredFrom else { return false }
            return week.start >= coveredFrom
        }.map { SpendingAnalysis.entries(in: $0, data: data) }

        let periodDays = Calendar.current.dateComponents([.day], from: period.startDate, to: period.endDate).day ?? 0
        var result: [PersistentIdentifier: Numbers] = [:]
        for category in categories {
            let spentThisWeek = SpendingAnalysis.total(for: category, in: thisWeek).counted
            let totals = earlier.map { SpendingAnalysis.total(for: category, in: $0).counted }
            result[category.persistentModelID] = Numbers(
                thisWeek: spentThisWeek,
                average: average(totals),
                weeklyBudget: weeklyBudget(period.budget(for: category), periodDays: periodDays))
        }
        return result
    }
}
