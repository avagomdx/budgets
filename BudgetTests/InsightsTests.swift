import XCTest
import SwiftData
@testable import Budget

/// The numbers behind Insights and looking back, and hiding amounts.
@MainActor
final class InsightsTests: XCTestCase {
    private var context: ModelContext!
    private var food: BudgetCategory!
    private var fun: BudgetCategory!
    private var may: BudgetPeriod!
    private var june: BudgetPeriod!

    private func day(_ m: Int, _ d: Int) -> Date { TestDates.day(2026, m, d) }

    override func setUp() async throws {
        context = try makeTestContext()
        food = BudgetCategory(name: "Food", icon: "cart", colorName: "green", budget: 0, sortOrder: 0)
        fun = BudgetCategory(name: "Fun", icon: "star", colorName: "blue", budget: 0, sortOrder: 1)
        context.insert(food)
        context.insert(fun)
        may = BudgetPeriod(startDate: day(5, 1), endDate: day(6, 1), isCheckedIn: true)
        june = BudgetPeriod(startDate: day(6, 1), endDate: day(7, 1), isCheckedIn: true)
        context.insert(may)
        context.insert(june)
        spend("100", food, day(5, 2), "Market")
        spend("50", food, day(5, 20), "Market")
        spend("30", fun, day(5, 3), "Cinema")
        spend("60", food, day(6, 2), "Market")
        spend("80", fun, day(6, 4), "Cinema")
        spend("5", nil, day(6, 5), "Kiosk")
    }

    override func tearDown() async throws {
        AppFormat.hidesAmounts = false
    }

    private func spend(_ amount: String, _ category: BudgetCategory?, _ date: Date, _ note: String) {
        let item = Expense(amount: d(amount), date: date, note: note, category: nil)
        context.insert(item)
        item.category = category
    }

    private var expenses: [Expense] { (try? context.fetch(FetchDescriptor<Expense>())) ?? [] }

    func testReportOfOnePeriod() {
        let rent = PeriodFixedCost(name: "Rent", amount: 500, isSavings: false, sortOrder: 0, templateKey: "", detail: "")
        let saving = PeriodFixedCost(name: "Bike", amount: 40, isSavings: true, sortOrder: 1, templateKey: "", detail: "")
        context.insert(rent)
        context.insert(saving)
        rent.period = june
        saving.period = june
        let report = SpendingReport(periods: [june], expenses: expenses, categories: [food, fun])
        XCTAssertEqual(report.spent, 145)
        XCTAssertEqual(report.fixed, 500)
        XCTAssertEqual(report.savings, 40)
        XCTAssertEqual(report.left, -685)
        XCTAssertEqual(report.categories.map(\.name), ["No category", "Fun", "Food", "Savings"])
        XCTAssertEqual(report.categories.first?.total, 505)
        XCTAssertEqual(report.shops.map(\.total), [80, 60, 5])
    }

    func testReportOfMorePeriodsAddsUpShops() {
        let report = SpendingReport(periods: [may, june], expenses: expenses, categories: [food, fun])
        XCTAssertEqual(report.shops.first?.total, 210)
        XCTAssertEqual(report.shops.first?.count, 3)
        XCTAssertEqual(report.biggest.first?.money, 100)
    }

    func testPaceUpToTheSameDay() throws {
        let pace = try XCTUnwrap(PaceComparison(period: june, previous: may, expenses: expenses, today: day(6, 4)))
        XCTAssertEqual(pace.now.count, 4)
        XCTAssertEqual(pace.now.last?.total, 140)
        XCTAssertEqual(pace.before.last?.total, 180)
        XCTAssertEqual(pace.difference, 10)
        XCTAssertNil(PaceComparison(period: may, previous: nil, expenses: expenses))
    }

    func testLookingBack() {
        PeriodManager.setBudget(100, for: food, in: june, context: context)
        PeriodManager.setBudget(50, for: fun, in: june, context: context)
        let facts = LookBackView.Facts(period: june, previous: may, expenses: expenses, categories: [food, fun])
        XCTAssertEqual(facts.budgeted, 2)
        XCTAssertEqual(facts.kept, 1)
        XCTAssertEqual(facts.over.map(\.amount), [30])
        XCTAssertEqual(facts.changes.map(\.amount), [-90, 50])
    }

    func testHiddenAmounts() {
        AppFormat.hidesAmounts = true
        XCTAssertEqual(d("12.50").asCurrency, AppFormat.hiddenAmount)
        XCTAssertFalse(AppFormat.currencySymbol.contains("•"))
        XCTAssertNotEqual(AppFormat.withAmounts { d("12.50").asCurrency }, AppFormat.hiddenAmount)
        XCTAssertTrue(AppFormat.hidesAmounts)
        // A message to someone else always has the amounts.
        let text = SplitExpenseView.requestText(title: "Dinner", date: day(6, 4), total: 60, perPerson: 20, payTo: " NL00 TEST ")
        XCTAssertFalse(text.contains(AppFormat.hiddenAmount))
        XCTAssertTrue(text.hasSuffix("You can send it to: NL00 TEST"))
    }
}
