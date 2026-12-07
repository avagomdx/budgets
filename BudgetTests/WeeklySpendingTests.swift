import XCTest
import SwiftData
@testable import Budget

@MainActor
final class WeeklySpendingTests: XCTestCase {
    private var calendar: Calendar {
        var calendar = TestDates.calendar
        calendar.firstWeekday = 2
        calendar.minimumDaysInFirstWeek = 4
        return calendar
    }

    func testWeeksRunFromMondayToSunday() {
        // Sunday 6 December 2026: the week started on Monday 30 November.
        let sunday = TestDates.day(2026, 12, 6).addingTimeInterval(20 * 3600)
        let weeks = WeeklySpending.weeks(now: sunday, calendar: calendar)
        XCTAssertEqual(weeks.count, WeeklySpending.averageWeeks + 1)
        XCTAssertEqual(weeks[0].start, TestDates.day(2026, 11, 30))
        XCTAssertEqual(weeks[0].end, TestDates.day(2026, 12, 7))
        XCTAssertTrue(weeks[0].isCurrent)
        XCTAssertEqual(weeks[1].start, TestDates.day(2026, 11, 23))
        XCTAssertFalse(weeks[1].isCurrent)
        XCTAssertEqual(weeks.last?.start, TestDates.day(2026, 10, 5))

        // Monday morning is a new week.
        let monday = TestDates.day(2026, 12, 7).addingTimeInterval(8 * 3600)
        XCTAssertEqual(WeeklySpending.weeks(now: monday, calendar: calendar)[0].start, TestDates.day(2026, 12, 7))
    }

    func testWeeklyBudget() {
        XCTAssertEqual(WeeklySpending.weeklyBudget(400, periodDays: 28), 100)
        XCTAssertEqual(WeeklySpending.weeklyBudget(400, periodDays: 30), d("93.33"))
        XCTAssertNil(WeeklySpending.weeklyBudget(0, periodDays: 30))
        XCTAssertNil(WeeklySpending.weeklyBudget(400, periodDays: 0))
    }

    func testAverageNeedsTwoWeeks() {
        XCTAssertNil(WeeklySpending.average([]))
        XCTAssertNil(WeeklySpending.average([80]))
        XCTAssertEqual(WeeklySpending.average([80, 100, 90]), 90)
        XCTAssertEqual(WeeklySpending.average([10, d("10.01")]), d("10.01"))
    }

    func testThisWeekAndAverageFromExpenses() throws {
        let context = try makeTestContext()
        let now = Date.now
        let groceries = BudgetCategory(name: "Groceries", icon: "cart", colorName: "green", budget: 0, sortOrder: 0)
        context.insert(groceries)
        let start = Calendar.current.date(byAdding: .day, value: -70, to: Calendar.current.startOfDay(for: now))!
        let end = Calendar.current.date(byAdding: .day, value: 10, to: Calendar.current.startOfDay(for: now))!
        let period = PeriodManager.createPeriod(start: start, end: end, checkedIn: true, context: context)
        PeriodManager.setBudget(800, for: groceries, in: period, context: context)

        let weeks = WeeklySpending.weeks(now: now)
        // 50 this week, 100 in each of the two weeks before.
        for (week, amount) in [(weeks[0], Decimal(50)), (weeks[1], 100), (weeks[2], 100)] {
            let expense = Expense(amount: amount, date: week.start.addingTimeInterval(3600), note: "Shop", category: nil)
            context.insert(expense)
            expense.category = groceries
        }
        try context.save()

        let expenses = try context.fetch(FetchDescriptor<Expense>())
        let periods = try context.fetch(FetchDescriptor<BudgetPeriod>())
        let data = SpendingAnalysis.Inputs(context: context, expenses: expenses, categories: [groceries], periods: periods)
        let all = WeeklySpending.make(period: period, categories: [groceries], data: data, now: now)
        let numbers = try XCTUnwrap(all[groceries.persistentModelID])
        XCTAssertEqual(numbers.thisWeek, 50)
        XCTAssertEqual(numbers.weeklyBudget, d("70"))  // 800 over 80 days, times 7
        // The weeks since the period started count; weeks without groceries count as 0.
        let covered = weeks.dropFirst().filter { $0.start >= start }.count
        XCTAssertEqual(numbers.average, (Decimal(200) / Decimal(covered)).roundedToCents)
    }
}
