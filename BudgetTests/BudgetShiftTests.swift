import XCTest
import SwiftData
@testable import Budget

/// Moving budgets, keeping what's left, subcategories, trips, saving by itself and price history.
@MainActor
final class BudgetShiftTests: XCTestCase {
    private var context: ModelContext!

    override func setUp() async throws {
        context = try makeTestContext()
    }

    private func day(_ y: Int, _ m: Int, _ d: Int) -> Date { TestDates.day(y, m, d) }

    private func category(_ name: String, _ order: Int = 0) -> BudgetCategory {
        let item = BudgetCategory(name: name, icon: "tag", colorName: "blue", budget: 0, sortOrder: order)
        context.insert(item)
        return item
    }

    private func period(_ start: Date, _ end: Date) -> BudgetPeriod {
        let item = BudgetPeriod(startDate: start, endDate: end, isCheckedIn: true)
        context.insert(item)
        return item
    }

    @discardableResult
    private func spend(_ amount: String, _ category: BudgetCategory?, _ date: Date, note: String = "Shop") -> Expense {
        let item = Expense(amount: d(amount), date: date, note: note, category: nil)
        item.source = "bank"
        context.insert(item)
        item.category = category
        return item
    }

    // MARK: Moving

    func testMovingOnlyChangesThisPeriod() {
        let food = category("Food"), fun = category("Fun", 1)
        let june = period(day(2026, 6, 1), day(2026, 7, 1))
        PeriodManager.setBudget(300, for: food, in: june, context: context)
        PeriodManager.setBudget(100, for: fun, in: june, context: context)

        PeriodManager.moveBudget(40, from: fun, to: food, in: june, context: context)
        XCTAssertEqual(june.budget(for: food), 340)
        XCTAssertEqual(june.budget(for: fun), 60)
        XCTAssertEqual(june.totalBudgets, 400)

        let july = period(day(2026, 7, 1), day(2026, 8, 1))
        PeriodManager.copyBudgets(into: july, from: june, context: context)
        XCTAssertEqual(july.budget(for: food), 300)
        XCTAssertEqual(july.budget(for: fun), 100)

        PeriodManager.moveBudget(-40, from: fun, to: food, in: june, context: context)
        XCTAssertEqual(june.budget(for: food), 300)
    }

    // MARK: Keeping what's left

    func testWhatIsLeftMovesOnPerCategory() {
        let clothes = category("Clothes"), food = category("Food", 1)
        let periods = [period(day(2026, 4, 1), day(2026, 5, 1)), period(day(2026, 5, 1), day(2026, 6, 1)),
                       period(day(2026, 6, 1), day(2026, 7, 1)), period(day(2026, 7, 1), day(2026, 8, 1))]
        for item in periods {
            PeriodManager.setBudget(50, for: clothes, in: item, context: context)
            PeriodManager.setBudget(200, for: food, in: item, context: context)
        }
        clothes.carryOver = true
        clothes.carrySince = day(2026, 5, 1)
        spend("20", clothes, day(2026, 5, 10))
        spend("95", clothes, day(2026, 6, 5))

        for _ in 0..<2 { BudgetCarry.refresh(context: context, now: day(2026, 6, 10)) }
        // April isn't counted: it was before you turned it on.
        XCTAssertEqual(periods.map { $0.budget(for: clothes) }, [50, 50, 80, 50])
        XCTAssertEqual(periods[2].budget(for: food), 200)

        // July has started: June was 15 over, so that's taken off.
        BudgetCarry.refresh(context: context, now: day(2026, 7, 3))
        XCTAssertEqual(periods[3].budget(for: clothes), 35)

        clothes.carryOver = false
        BudgetCarry.refresh(context: context, now: day(2026, 7, 3))
        XCTAssertEqual(periods.map { $0.budget(for: clothes) }, [50, 50, 50, 50])
    }

    // MARK: Subcategories

    func testSubcategoryGoesToTheShopsOtherPayments() {
        let food = category("Food")
        food.subList = ["Supermarket", "Eating out"]
        let first = spend("10", food, day(2026, 6, 2), note: "Corner Cafe")
        let second = spend("15", food, day(2026, 6, 3), note: "Corner Cafe")
        spend("30", food, day(2026, 6, 4), note: "Market")
        Subcategories.set("Eating out", for: first, context: context)
        XCTAssertEqual(second.shownSub, "Eating out")

        let all = (try? context.fetch(FetchDescriptor<Expense>())) ?? []
        let totals = Subcategories.totals(all, in: food)
        XCTAssertEqual(totals.map(\.name), [nil, "Eating out"])
        XCTAssertEqual(totals.map(\.amount), [30, 25])

        food.subList = ["Supermarket"]
        XCTAssertNil(first.shownSub)
    }

    // MARK: Trips

    func testTripCountsItsDaysAndYourChoices() {
        // Whole days, as you pick them: in the time zone of the device.
        func day(_ y: Int, _ m: Int, _ d: Int) -> Date {
            Calendar.current.date(from: DateComponents(year: y, month: m, day: d))!
        }
        let trip = TripBudget(name: "City trip", icon: "airplane", colorName: "teal", amount: 500,
                              startDate: day(2026, 6, 10), endDate: day(2026, 6, 14))
        context.insert(trip)
        spend("100", nil, day(2026, 6, 10))
        spend("50", nil, day(2026, 6, 14).addingTimeInterval(20 * 3600))
        spend("7", nil, day(2026, 6, 15))
        spend("120", nil, day(2026, 5, 1)).tripKey = trip.key
        spend("30", nil, day(2026, 6, 12)).tripKey = Trips.none
        let all = (try? context.fetch(FetchDescriptor<Expense>())) ?? []
        XCTAssertEqual(Trips.spent(trip, expenses: all), 270)

        let payday = day(2026, 7, 1)
        XCTAssertEqual(Trips.reserved([trip], until: payday, expenses: all, now: day(2026, 6, 11)).map(\.amount), [230])
        XCTAssertTrue(Trips.reserved([trip], until: payday, expenses: all, now: day(2026, 6, 15)).isEmpty)
        XCTAssertTrue(Trips.reserved([trip], until: day(2026, 6, 1), expenses: all, now: day(2026, 5, 20)).isEmpty)
        trip.reserves = false
        XCTAssertTrue(Trips.reserved([trip], until: payday, expenses: all, now: day(2026, 6, 11)).isEmpty)

        let key = trip.key
        Trips.delete(trip, context: context)
        XCTAssertFalse(all.contains { $0.tripKey == key })
    }

    // MARK: Saving

    private func transfer(_ id: String, _ amount: String, _ date: Date) -> FetchedTransaction {
        FetchedTransaction(id: id, date: date, amount: d(amount), isDebit: true, counterparty: "Savings Bank",
                           details: "", counterpartyIBAN: "", accountName: "Main")
    }

    func testTransfersCountForTheGoalOnce() throws {
        let june = period(day(2026, 6, 1), day(2026, 7, 1))
        let goal = SavingsGoal(name: "Bike", targetAmount: 900, deadline: nil, savedAmount: 100, linkedSavingsKey: "")
        context.insert(goal)
        Saving.link(MerchantKey.make("Savings Bank"), to: goal)
        goal.transfersSince = day(2026, 6, 5)
        let items = [transfer("a", "50", day(2026, 6, 2)), transfer("b", "75", day(2026, 6, 6))]
        for _ in 0..<2 { Saving.record(items, context: context) }

        XCTAssertEqual(goal.saved, 175)
        XCTAssertEqual((june.fixedCosts ?? []).map(\.money), [75])
        XCTAssertTrue(june.fixedCosts?.first?.isSavings == true)
        // And it isn't spending.
        XCTAssertEqual(BankSync.addForReview(items, ownIBANs: [], context: context), 0)
        XCTAssertEqual(try context.fetch(FetchDescriptor<Expense>()).count, 0)
    }

    func testAFollowedAccountIsTheProgress() {
        let goal = SavingsGoal(name: "Bike", targetAmount: 900, deadline: nil, savedAmount: 100, linkedSavingsKey: "")
        context.insert(goal)
        goal.accountUID = "savings"
        XCTAssertEqual(GoalMath.progress(of: goal, periods: [], balances: ["savings": 640]), 640)
        XCTAssertEqual(GoalMath.progress(of: goal, periods: [], balances: [:]), 100)
    }

    func testLeftoverGoesToTheGoal() {
        let june = period(day(2026, 6, 1), day(2026, 7, 1))
        let goal = SavingsGoal(name: "Bike", targetAmount: 900, deadline: nil, savedAmount: 0, linkedSavingsKey: "")
        goal.place = .counted
        context.insert(goal)
        Saving.moveLeftover(60, to: goal, in: june, context: context)
        XCTAssertEqual(goal.saved, 60)
        XCTAssertEqual(june.totalFixedCosts, 60)
        // It stays on the same account, so nothing has to go out any more.
        XCTAssertEqual(FixedCostStatus.stillToPay(june.fixedCosts![0], templates: [], hasBank: true), 0)
    }

    // MARK: Subscriptions and prices

    func testYearlyCancelDayComesBack() {
        let template = FixedCostTemplate(name: "Music", amount: 100, frequency: .yearly, mode: .whenDue,
                                         anchorDate: day(2026, 1, 10), isSavings: false, sortOrder: 0)
        XCTAssertNil(template.nextCancelBy())
        template.isSubscription = true
        template.cancelBy = day(2025, 12, 10)
        XCTAssertEqual(template.nextCancelBy(now: day(2026, 6, 1)), day(2026, 12, 10))
        template.frequency = .monthly
        XCTAssertEqual(template.nextCancelBy(now: day(2026, 6, 1)), day(2025, 12, 10))
    }

    func testLooksLikeASubscription() {
        XCTAssertTrue(SubscriptionsView.looksLikeOne("Netflix Standard"))
        XCTAssertTrue(SubscriptionsView.looksLikeOne("HBO Max"))
        XCTAssertFalse(SubscriptionsView.looksLikeOne("Maximum Rent"))
    }

    func testPriceHistoryKeepsOnlyChanges() {
        let template = FixedCostTemplate(name: "Streaming", amount: d("13.99"), frequency: .monthly, mode: .whenDue,
                                         anchorDate: day(2026, 1, 10), isSavings: false, sortOrder: 0)
        context.insert(template)
        func paid(_ id: String, _ amount: String, _ month: Int) -> HistoryPayment {
            HistoryPayment(id: id, date: day(2026, month, 10), amount: d(amount), name: "Streaming", details: "", account: "Main", mcc: "")
        }
        let history = [paid("4", "13.99", 4), paid("1", "11.99", 1), paid("2", "11.99", 2), paid("3", "13.99", 3), paid("5", "99", 4)]
        let points = PriceHistory.points(for: template, payments: history, periods: [])
        XCTAssertEqual(points.map(\.amount), [d("11.99"), d("13.99")])
        XCTAssertEqual(points.last?.date, day(2026, 3, 10))
    }

    func testEverythingIsInTheBackup() throws {
        let food = category("Food")
        food.subList = ["Eating out"]
        food.carryOver = true
        food.carrySince = day(2026, 5, 1)
        let june = period(day(2026, 6, 1), day(2026, 7, 1))
        PeriodManager.setBudget(100, for: food, in: june, context: context)
        PeriodManager.moveBudget(20, from: nil, to: food, in: june, context: context)
        let trip = TripBudget(name: "City trip", icon: "airplane", colorName: "teal", amount: 500,
                              startDate: day(2026, 6, 10), endDate: day(2026, 6, 14))
        context.insert(trip)
        let expense = spend("10", food, day(2026, 6, 2))
        expense.subName = "Eating out"
        expense.tripKey = trip.key
        try context.save()

        let backup = BackupManager.makeBackup(context: context)
        XCTAssertEqual(backup.categories.first?.subcategories, ["Eating out"])
        XCTAssertEqual(backup.categories.first?.carrySince, day(2026, 5, 1))
        XCTAssertEqual(backup.periods.first?.budgets?.first?.amount, 100)
        XCTAssertEqual(backup.periods.first?.budgets?.first?.moved, 20)
        XCTAssertEqual(backup.trips?.first?.key, trip.key)
        XCTAssertEqual(backup.expenses.first?.subcategory, "Eating out")
        XCTAssertEqual(backup.expenses.first?.tripKey, trip.key)
    }
}
