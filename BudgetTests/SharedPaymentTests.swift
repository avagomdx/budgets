import XCTest
import SwiftData
@testable import Budget

@MainActor
final class SharedPaymentTests: XCTestCase {
    private func category(_ name: String, _ order: Int, in context: ModelContext) -> BudgetCategory {
        let category = BudgetCategory(name: name, icon: "tag", colorName: "green", budget: 0, sortOrder: order)
        context.insert(category)
        return category
    }

    private func money(_ id: String, _ amount: String, from name: String, days: Double = 0,
                       in context: ModelContext) -> IncomingPayment {
        let payment = IncomingPayment(externalID: id, name: name, amount: d(amount),
                                      date: Date.now.addingTimeInterval(days * 86_400), accountName: "", details: "")
        context.insert(payment)
        return payment
    }

    /// € 200 for ten people, nine of whom pay back.
    private func groupOrder(in context: ModelContext, category: BudgetCategory) throws -> Expense {
        let expense = Expense(amount: d("200"), date: Date.now.addingTimeInterval(-86_400), note: "Food order", category: nil)
        context.insert(expense)
        expense.category = category
        expense.splitOthers = 9
        try context.save()
        return expense
    }

    func testShareMath() {
        var shares = ShareMath.shares(total: 100, parts: [30, 20], repaid: 0)
        XCTAssertEqual(shares.main, 50)
        XCTAssertEqual(shares.parts, [30, 20])
        // Paid back comes off the main category first, then the others.
        shares = ShareMath.shares(total: 100, parts: [30, 20], repaid: 60)
        XCTAssertEqual(shares.main, 0)
        XCTAssertEqual(shares.parts, [20, 20])
        // More back than it cost: you gained on it.
        shares = ShareMath.shares(total: 100, parts: [30], repaid: 110)
        XCTAssertEqual(shares.main, -10)
        XCTAssertEqual(shares.parts, [0])
        // The amount became lower after splitting.
        shares = ShareMath.shares(total: 40, parts: [30, 20], repaid: 0)
        XCTAssertEqual(shares.main, 0)
        XCTAssertEqual(shares.parts, [30, 10])
        // A refund stays a refund.
        XCTAssertEqual(ShareMath.shares(total: -20, parts: [], repaid: 0).main, -20)

        XCTAssertEqual(ShareMath.perPerson(total: 200, others: 9, includesMe: true), 20)
        XCTAssertEqual(ShareMath.perPerson(total: 100, others: 2, includesMe: true), d("33.34"))
        XCTAssertEqual(ShareMath.perPerson(total: 100, others: 2, includesMe: false), 50)
        XCTAssertNil(ShareMath.perPerson(total: 100, others: 0, includesMe: true))
    }

    func testPaymentInMoreCategoriesCountsInEach() throws {
        let context = try makeTestContext()
        let period = PeriodManager.createPeriod(start: Date.now.addingTimeInterval(-10 * 86_400),
                                                end: Date.now.addingTimeInterval(20 * 86_400), checkedIn: true, context: context)
        let groceries = category("Groceries", 0, in: context)
        let gifts = category("Gifts", 1, in: context)
        let expense = Expense(amount: d("80"), date: .now, note: "Shop", category: nil)
        context.insert(expense)
        expense.category = groceries
        expense.setParts([(gifts, d("25.50"))], context: context)
        try context.save()

        var all = try context.fetch(FetchDescriptor<Expense>())
        XCTAssertEqual(PeriodManager.spent(in: period, category: groceries, expenses: all), d("54.50"))
        XCTAssertEqual(PeriodManager.spent(in: period, category: gifts, expenses: all), d("25.50"))
        XCTAssertEqual(PeriodManager.spent(in: period, expenses: all), 80)
        XCTAssertEqual(expense.categoryText, "Groceries + Gifts")

        // Back to one category.
        expense.setParts([], context: context)
        try context.save()
        all = try context.fetch(FetchDescriptor<Expense>())
        XCTAssertEqual(PeriodManager.spent(in: period, category: groceries, expenses: all), 80)
        XCTAssertEqual(PeriodManager.spent(in: period, category: gifts, expenses: all), 0)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<ExpensePart>()), 0)
    }

    func testOnlyYourOwnPartCountsOnceEveryonePaidBack() throws {
        let context = try makeTestContext()
        let food = category("Food", 0, in: context)
        let expense = try groupOrder(in: context, category: food)
        XCTAssertEqual(expense.perPerson, 20)
        XCTAssertEqual(expense.sharedText, "0 of 9 paid back")

        for index in 1...7 {
            IncomingPayments.set(money("m\(index)", "20", from: "Person \(index)", in: context), to: .payback,
                                 expense: expense, context: context)
        }
        XCTAssertEqual(expense.sharedText, "7 of 9 paid back")
        XCTAssertEqual(expense.netMoney, 60)

        // Someone pays for two.
        let double = money("double", "40", from: "A couple", in: context)
        IncomingPayments.set(double, to: .payback, expense: expense, context: context)
        XCTAssertEqual(double.people, 2)
        XCTAssertFalse(expense.isWaitingForOthers)
        XCTAssertEqual(expense.counted(in: food), 20)

        // It was for something else after all.
        IncomingPayments.unlink(double, context: context)
        XCTAssertTrue(double.needsCheck)
        XCTAssertEqual(expense.sharedText, "7 of 9 paid back")
        XCTAssertEqual(expense.netMoney, 60)
    }

    func testRecognisesWhoPaysBack() throws {
        let context = try makeTestContext()
        let expense = try groupOrder(in: context, category: category("Food", 0, in: context))
        func likely(_ payment: IncomingPayment) -> Expense? {
            IncomingPayments.likelyExpense(for: payment, shared: [expense])
        }
        XCTAssertNotNil(likely(money("a", "20", from: "Someone", in: context)))
        XCTAssertNotNil(likely(money("b", "19.50", from: "Someone", in: context)))
        XCTAssertNotNil(likely(money("c", "60", from: "For three", in: context)))
        XCTAssertNil(likely(money("d", "150", from: "Something else", in: context)))
        XCTAssertNil(likely(money("e", "20", from: "Long before", days: -10, in: context)))

        // Everyone paid: nothing to recognise anymore.
        expense.repaidPeople = 9
        XCTAssertNil(likely(money("f", "20", from: "Someone", in: context)))
    }

    func testCashPaybackAndDeletedPayment() throws {
        let context = try makeTestContext()
        let savedCounted = UserDefaults.standard.object(forKey: CashWallet.countedKey)
        let savedAt = UserDefaults.standard.object(forKey: CashWallet.countedAtKey)
        defer {
            UserDefaults.standard.set(savedCounted, forKey: CashWallet.countedKey)
            UserDefaults.standard.set(savedAt, forKey: CashWallet.countedAtKey)
        }
        CashWallet.restore(counted: 10, countedAt: Date.now.addingTimeInterval(-3600))
        let expense = try groupOrder(in: context, category: category("Food", 0, in: context))

        IncomingPayments.addCashPayback(20, for: expense, context: context)
        XCTAssertEqual(CashWallet.currentBalance(context: context), 30)
        XCTAssertEqual(expense.netMoney, 180)
        let cash = try XCTUnwrap(IncomingPayments.repayments(of: expense, context: context).first)
        IncomingPayments.unlink(cash, context: context)
        XCTAssertEqual(CashWallet.currentBalance(context: context), 10)
        XCTAssertEqual(expense.netMoney, 200)

        // Deleting the payment: the money that came in is to check again.
        let payment = money("m1", "20", from: "Person", in: context)
        IncomingPayments.set(payment, to: .payback, expense: expense, context: context)
        PaymentActions.delete(expense, context: context)
        XCTAssertTrue(payment.needsCheck)
    }

    func testBackupKeepsCategoriesAndWhoPaidBack() throws {
        let context = try makeTestContext()
        let food = category("Food", 0, in: context)
        let gifts = category("Gifts", 1, in: context)
        let expense = try groupOrder(in: context, category: food)
        expense.setParts([(gifts, 15)], context: context)
        IncomingPayments.set(money("m1", "20", from: "Person", in: context), to: .payback, expense: expense, context: context)
        IncomingPayments.set(money("m2", "40", from: "Couple", in: context), to: .payback, expense: expense, context: context)

        let backup = BackupManager.makeBackup(context: context)
        let data = try BackupParts.encoder.encode(backup)
        let other = try makeTestContext()
        BackupManager.restore(try BackupManager.decode(data), context: other)

        let restored = try XCTUnwrap(try other.fetch(FetchDescriptor<Expense>()).first)
        XCTAssertEqual(restored.categoryText, "Food + Gifts")
        XCTAssertEqual(restored.netMoney, 140)
        XCTAssertEqual(restored.sharedText, "3 of 9 paid back")
        XCTAssertEqual(IncomingPayments.repayments(of: restored, context: other).map(\.externalID).sorted(), ["m1", "m2"])
    }

    // MARK: Counting for two categories

    func testPaymentThatCountsForTwoCategories() throws {
        let context = try makeTestContext()
        let period = PeriodManager.createPeriod(start: Date.now.addingTimeInterval(-10 * 86_400),
                                                end: Date.now.addingTimeInterval(20 * 86_400), checkedIn: true, context: context)
        let vacation = category("Vacation", 0, in: context)
        let gifts = category("Gifts", 1, in: context)
        PeriodManager.setBudget(500, for: vacation, in: period, context: context)
        PeriodManager.setBudget(200, for: gifts, in: period, context: context)
        let expense = Expense(amount: 100, date: .now, note: "Dinner", category: nil)
        context.insert(expense)
        expense.category = vacation
        expense.setAlso([gifts])
        try context.save()

        let all = try context.fetch(FetchDescriptor<Expense>())
        // In full in both, once in the total, and not "without a category".
        XCTAssertEqual(PeriodManager.spent(in: period, category: vacation, expenses: all), 100)
        XCTAssertEqual(PeriodManager.spent(in: period, category: gifts, expenses: all), 100)
        XCTAssertEqual(PeriodManager.spent(in: period, expenses: all), 100)
        XCTAssertEqual(PeriodManager.spentWithoutCategory(in: period, expenses: all), 0)
        XCTAssertEqual(expense.categoryText, "Vacation, also Gifts")
        // Looking ahead it uses up one budget: 400 + 200, not 400 + 100.
        XCTAssertEqual(PeriodManager.restOfBudgets(in: period, categories: [vacation, gifts], expenses: all), 600)
        // Without a budget for its own category, it uses up the other one.
        PeriodManager.setBudget(0, for: vacation, in: period, context: context)
        XCTAssertEqual(PeriodManager.restOfBudgets(in: period, categories: [vacation, gifts], expenses: all), 100)

        // Only your own part counts, in both.
        let payment = money("m1", "40", from: "Friend", in: context)
        IncomingPayments.set(payment, to: .payback, expense: expense, context: context)
        XCTAssertEqual(PeriodManager.spent(in: period, category: gifts, expenses: all), 60)

        // Changed to the category it also counted for: once, not twice.
        expense.category = gifts
        XCTAssertEqual(PeriodManager.spent(in: period, category: gifts, expenses: all), 60)
        XCTAssertEqual(expense.categoryText, "Gifts")
    }

    func testDeletingACategoryKeepsTheOther() throws {
        let context = try makeTestContext()
        let vacation = category("Vacation", 0, in: context)
        let gifts = category("Gifts", 1, in: context)
        let expense = Expense(amount: 100, date: .now, note: "Dinner", category: nil)
        context.insert(expense)
        expense.category = vacation
        expense.setAlso([gifts])
        try context.save()

        CategoryFactory.delete(vacation, context: context)
        XCTAssertEqual(expense.category?.name, "Gifts")
        XCTAssertTrue(expense.alsoCounted.isEmpty)
        CategoryFactory.delete(gifts, context: context)
        XCTAssertNil(expense.category)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<Expense>()), 1)
    }

    func testBackupKeepsWhatItAlsoCountsFor() throws {
        let context = try makeTestContext()
        let vacation = category("Vacation", 0, in: context)
        let gifts = category("Gifts", 1, in: context)
        let expense = Expense(amount: 100, date: .now, note: "Dinner", category: nil)
        context.insert(expense)
        expense.category = vacation
        expense.setAlso([gifts])
        try context.save()

        let data = try BackupParts.encoder.encode(BackupManager.makeBackup(context: context))
        let other = try makeTestContext()
        BackupManager.restore(try BackupManager.decode(data), context: other)
        let restored = try XCTUnwrap(try other.fetch(FetchDescriptor<Expense>()).first)
        XCTAssertEqual(restored.categoryText, "Vacation, also Gifts")
    }
}
