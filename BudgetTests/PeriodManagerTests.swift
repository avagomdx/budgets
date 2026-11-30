import XCTest
import SwiftData
@testable import Budget

@MainActor
final class PeriodManagerTests: XCTestCase {
    private var context: ModelContext!

    override func setUp() async throws {
        context = try makeTestContext()
    }

    private func day(_ y: Int, _ m: Int, _ d: Int) -> Date { TestDates.day(y, m, d) }

    @discardableResult
    private func period(_ start: Date, _ end: Date, income: Decimal, fixed: Decimal = 0) -> BudgetPeriod {
        let period = PeriodManager.createPeriod(start: start, end: end, checkedIn: true, context: context)
        let entry = IncomeEntry(name: "Salary", amount: income, isExtra: false, date: start, sortOrder: 0, sourceKey: "")
        context.insert(entry)
        entry.period = period
        if fixed > 0 {
            let cost = PeriodFixedCost(name: "Rent", amount: fixed, isSavings: false, sortOrder: 0, templateKey: "", detail: "")
            context.insert(cost)
            cost.period = period
        }
        return period
    }

    @discardableResult
    private func expense(_ amount: Decimal, on date: Date, category: BudgetCategory? = nil) -> Expense {
        let expense = Expense(amount: amount, date: date, note: "", category: category)
        context.insert(expense)
        return expense
    }

    private var allExpenses: [Expense] {
        (try? context.fetch(FetchDescriptor<Expense>())) ?? []
    }

    func testLeftToSpendIsIncomeMinusFixedMinusPlannedMinusSpent() throws {
        let november = period(day(2026, 11, 20), day(2026, 12, 21), income: 2000, fixed: 800)
        context.insert(PlannedPayment(name: "Credit card", amount: 100, date: day(2026, 12, 1)))
        expense(250, on: day(2026, 11, 25))
        expense(50, on: day(2026, 12, 20))
        expense(999, on: day(2026, 12, 21))  // next period
        try context.save()

        XCTAssertEqual(PeriodManager.spent(in: november, expenses: allExpenses), 300)
        XCTAssertEqual(PeriodManager.leftToSpend(in: november, expenses: allExpenses), 800)
    }

    func testLeftoverMovesToTheNextPeriod() throws {
        period(day(2026, 10, 20), day(2026, 11, 20), income: 1000, fixed: 600)
        let november = period(day(2026, 11, 20), day(2026, 12, 21), income: 1000, fixed: 600)
        expense(150, on: day(2026, 10, 30))  // 250 left in October
        expense(100, on: day(2026, 11, 30))
        try context.save()

        XCTAssertEqual(PeriodManager.carriedOver(into: november, expenses: allExpenses), 250)
        XCTAssertEqual(PeriodManager.leftToSpend(in: november, expenses: allExpenses), 550)
    }

    func testPlannedPaymentsOfEarlierPeriodsAreCarriedOver() throws {
        period(day(2026, 9, 20), day(2026, 10, 20), income: 1000, fixed: 900)
        period(day(2026, 10, 20), day(2026, 11, 20), income: 1000, fixed: 600)
        let november = period(day(2026, 11, 20), day(2026, 12, 21), income: 1000)
        context.insert(PlannedPayment(name: "Pay back", amount: 75, date: day(2026, 10, 20)))
        context.insert(PlannedPayment(name: "Later", amount: 500, date: day(2026, 12, 1)))
        expense(20, on: day(2026, 9, 20))
        expense(5, on: day(2026, 11, 19))
        try context.save()

        // September: 1000 − 900 − 20 = 80. October: 1000 − 600 − 75 − 5 = 320.
        XCTAssertEqual(PeriodManager.carriedOver(into: november, expenses: allExpenses), 400)
    }

    func testExpensesOutsideEveryPeriodAreIgnored() throws {
        period(day(2026, 10, 20), day(2026, 11, 20), income: 100)
        let november = period(day(2026, 11, 20), day(2026, 12, 21), income: 0)
        expense(40, on: day(2026, 1, 1))
        try context.save()

        XCTAssertEqual(PeriodManager.carriedOver(into: november, expenses: allExpenses), 100)
    }

    func testOverspendingIsCarriedOverAsANegativeAmount() throws {
        period(day(2026, 10, 20), day(2026, 11, 20), income: 500, fixed: 400)
        let november = period(day(2026, 11, 20), day(2026, 12, 21), income: 500, fixed: 400)
        expense(130, on: day(2026, 11, 1))
        try context.save()

        XCTAssertEqual(PeriodManager.carriedOver(into: november, expenses: allExpenses), -30)
    }

    func testManySmallAmountsAddUpExactly() throws {
        let november = period(day(2026, 11, 20), day(2026, 12, 21), income: 0)
        for _ in 0..<10 {
            expense(d("0.1"), on: day(2026, 11, 25))
        }
        expense(d("0.2"), on: day(2026, 11, 25))
        try context.save()

        XCTAssertEqual(PeriodManager.spent(in: november, expenses: allExpenses), d("1.2"))
    }

    func testAmountsSurviveSavingAndReading() throws {
        let november = period(day(2026, 11, 20), day(2026, 12, 21), income: d("2345.67"))
        let lunch = expense(d("12.34"), on: day(2026, 11, 21))
        lunch.money += d("0.01")
        try context.save()

        let fetched = try XCTUnwrap(try context.fetch(FetchDescriptor<Expense>()).first)
        XCTAssertEqual(fetched.money, d("12.35"))
        XCTAssertEqual(november.totalIncome, d("2345.67"))
    }

    func testNewPeriodCopiesTheBudgetsOfThePeriodBefore() throws {
        let groceries = BudgetCategory(name: "Groceries", icon: "cart", colorName: "green", budget: 400, sortOrder: 0)
        context.insert(groceries)
        let october = period(day(2026, 10, 20), day(2026, 11, 20), income: 1000)
        XCTAssertEqual(october.budget(for: groceries), 400)

        PeriodManager.setBudget(350, for: groceries, in: october, context: context)
        let november = period(day(2026, 11, 20), day(2026, 12, 21), income: 1000)
        XCTAssertEqual(november.budget(for: groceries), 350)
        XCTAssertEqual(PeriodManager.spent(in: november, category: groceries, expenses: allExpenses), 0)
    }

    func testFixedCostTemplatesAreChargedPerPeriod() throws {
        let rent = FixedCostTemplate(name: "Rent", amount: 850, frequency: .monthly, mode: .whenDue,
                                     anchorDate: day(2026, 1, 1), isSavings: false, sortOrder: 0)
        let insurance = FixedCostTemplate(name: "Car insurance", amount: 600, frequency: .yearly, mode: .spread,
                                          anchorDate: day(2026, 1, 1), isSavings: false, sortOrder: 1)
        context.insert(rent)
        context.insert(insurance)
        let november = PeriodManager.createPeriod(start: day(2026, 11, 20), end: day(2026, 12, 21),
                                                  checkedIn: true, context: context)
        XCTAssertEqual(november.totalFixedCosts, 900)
    }
}
