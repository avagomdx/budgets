import XCTest
import SwiftData
@testable import Budget

/// Money that leaves the balance before the bank sends the payment (Trade Republic).
@MainActor
final class BalanceGapTests: XCTestCase {
    private var context: ModelContext!
    private var gaps: BalanceGaps!
    private var account: BankAccountLink!
    private var storage: UserDefaults!
    private let suite = "BalanceGapTests"

    override func setUp() async throws {
        context = try makeTestContext()
        storage = UserDefaults(suiteName: suite)
        storage.removePersistentDomain(forName: suite)
        gaps = BalanceGaps(defaults: storage)
        account = BankAccountLink(uid: "a1", iban: "", name: "Cash account", currency: "EUR")
        context.insert(account)
        BalanceGaps.shared.reset()
    }

    override func tearDown() async throws {
        BalanceGaps.shared.reset()
    }

    private func date(_ day: Int) -> Date {
        Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: day, hour: 12))!
    }

    private func tx(_ id: String, _ amount: String, _ day: Int, isDebit: Bool = true, name: String = "") -> FetchedTransaction {
        FetchedTransaction(id: id, date: date(day), amount: d(amount), isDebit: isDebit, counterparty: name,
                           accountName: "Cash account")
    }

    private func sync(_ balance: String, _ booked: [FetchedTransaction], day: Int, into target: BalanceGaps? = nil) {
        // The same order as a real sync: first the payments, then the balance.
        PendingPayments.reconcile(pending: [], booked: booked, allAccountsFetched: true, context: context)
        (target ?? gaps).update(accounts: [account], transactions: booked, from: date(day).addingTimeInterval(-5 * 86_400),
                                balances: ["a1": d(balance)], home: "EUR", context: context, now: date(day))
    }

    private var expenses: [Expense] { (try? context.fetch(FetchDescriptor<Expense>())) ?? [] }
    private var asked: [Decimal] { gaps.toAsk(expenses: expenses).map(\.amount) }

    func testAsksOnceAndStopsWhenItIsBooked() {
        let old = tx("t1", "10", 20)
        sync("100", [old], day: 21)
        XCTAssertEqual(asked, [])
        sync("96.73", [old], day: 22)
        XCTAssertEqual(asked, [d("3.27")])
        sync("96.73", [old], day: 23)
        XCTAssertEqual(asked, [d("3.27")])
        sync("96.73", [old, tx("t2", "3.27", 24)], day: 24)
        XCTAssertEqual(asked, [])
        XCTAssertEqual(gaps.trails["a1"]?.gaps, [])
        XCTAssertEqual(gaps.trails["a1"]?.credits, [])
    }

    func testPaymentsAndIncomeThatAreBookedRightAwayAskNothing() {
        let old = tx("t1", "10", 20)
        sync("100", [old], day: 21)
        sync("145", [old, tx("t2", "5", 22), tx("t3", "50", 22, isDebit: false)], day: 22)
        XCTAssertEqual(asked, [])
    }

    func testIncomeThatIsBookedLaterDoesNotLookLikeAPayment() {
        let old = tx("t1", "10", 20)
        sync("100", [old], day: 21)
        sync("96.73", [old], day: 22)
        sync("196.73", [old], day: 23)
        XCTAssertEqual(asked, [d("3.27")])
        sync("196.73", [old, tx("t2", "100", 24, isDebit: false)], day: 24)
        XCTAssertEqual(asked, [d("3.27")])
        sync("196.73", [old, tx("t2", "100", 24, isDebit: false), tx("t3", "3.27", 25)], day: 25)
        XCTAssertEqual(asked, [])
    }

    func testANewPaymentWhileAnotherIsBooked() {
        let old = tx("t1", "10", 20)
        sync("100", [old], day: 21)
        sync("96.73", [old], day: 22)
        // 3.27 is booked, and 4.50 was just paid.
        sync("92.23", [old, tx("t2", "3.27", 23)], day: 23)
        XCTAssertEqual(asked, [d("4.50")])
    }

    func testTheSameAmountTwice() {
        let old = tx("t1", "10", 20)
        sync("100", [old], day: 21)
        sync("97", [old], day: 22)
        sync("94", [old, tx("t2", "3", 23)], day: 23)
        XCTAssertEqual(asked, [3])
        XCTAssertEqual(gaps.trails["a1"]?.gaps.count, 1)
    }

    func testAReservationThatIsReleased() {
        let old = tx("t1", "10", 20)
        sync("100", [old], day: 21)
        sync("50", [old], day: 22)
        sync("100", [old], day: 23)
        XCTAssertEqual(asked, [])
    }

    func testPaymentFromBeforeTheFirstSyncIsNotAGapLater() {
        let old = tx("t1", "10", 20)
        sync("96.73", [old], day: 21)
        sync("96.73", [old, tx("t2", "3.27", 22)], day: 22)
        XCTAssertEqual(asked, [])
        XCTAssertEqual(gaps.trails["a1"]?.credits, [])
    }

    func testYourAnswerBecomesTheBookedPayment() throws {
        gaps = .shared
        let food = BudgetCategory(name: "Groceries", icon: "cart", colorName: "green", budget: 100, sortOrder: 0)
        context.insert(food)
        let old = tx("t1", "10", 20)
        sync("100", [old], day: 21)
        sync("96.73", [old], day: 22)
        let gap = try XCTUnwrap(gaps.toAsk(expenses: expenses).first)
        let expense = Expense(amount: d("3.27"), date: date(22), note: "Albert Heijn", category: nil)
        context.insert(expense)
        expense.category = food
        gaps.assign(gap, to: expense)
        XCTAssertTrue(expense.isPending)
        XCTAssertEqual(asked, [])
        // Not booked yet: it stays.
        sync("96.73", [old], day: 23)
        XCTAssertEqual(expenses.count, 1)
        // Eight days later.
        sync("96.73", [old, tx("t2", "3.27", 30)], day: 30)
        XCTAssertEqual(expenses.count, 1)
        XCTAssertEqual(expense.externalID, "t2")
        XCTAssertFalse(expense.isPending)
        XCTAssertEqual(expense.title, "Albert Heijn")
        XCTAssertEqual(expense.category?.name, "Groceries")
        XCTAssertEqual(asked, [])
    }

    func testTwoPaymentsInOneGap() throws {
        gaps = .shared
        let old = tx("t1", "10", 20)
        sync("100", [old], day: 21)
        sync("92", [old], day: 22)
        XCTAssertEqual(asked, [8])
        let gap = try XCTUnwrap(gaps.toAsk(expenses: expenses).first)
        let coffee = Expense(amount: 3, date: date(22), note: "Coffee", category: nil)
        context.insert(coffee)
        gaps.assign(gap, to: coffee)
        XCTAssertEqual(asked, [5])
        sync("92", [old, tx("t2", "3", 23)], day: 23)
        XCTAssertEqual(coffee.externalID, "t2")
        XCTAssertEqual(asked, [5])
    }

    func testBookedInPiecesKeepsWhatYouFilledIn() throws {
        gaps = .shared
        let old = tx("t1", "10", 20)
        sync("100", [old], day: 21)
        sync("92", [old], day: 22)
        let gap = try XCTUnwrap(gaps.toAsk(expenses: expenses).first)
        let both = Expense(amount: 8, date: date(22), note: "Market", category: nil)
        context.insert(both)
        gaps.assign(gap, to: both)
        for (id, amount) in [("t2", "3"), ("t3", "5")] {
            let booked = Expense(amount: d(amount), date: date(23), note: MerchantKey.namelessTitle, category: nil)
            booked.externalID = id
            booked.source = "bank"
            booked.needsReview = true
            context.insert(booked)
        }
        sync("92", [old, tx("t2", "3", 23), tx("t3", "5", 23)], day: 23)
        XCTAssertEqual(expenses.map(\.money).sorted(), [3, 5])
        XCTAssertEqual(Set(expenses.map(\.title)), ["Market"])
    }

    func testAPaymentYouTypedInAlreadyIsNotAsked() {
        let old = tx("t1", "10", 20)
        sync("100", [old], day: 21)
        let expense = Expense(amount: d("3.27"), date: date(22), note: "Albert Heijn", category: nil)
        context.insert(expense)
        sync("96.73", [old], day: 22)
        XCTAssertEqual(asked, [])
        XCTAssertTrue(expense.isFromGap)
    }

    func testNotCountedStaysThatWayOnceBooked() throws {
        let old = tx("t1", "10", 20)
        sync("100", [old], day: 21)
        sync("96.73", [old], day: 22)
        gaps.dismiss(try XCTUnwrap(gaps.toAsk(expenses: expenses).first))
        let booked = Expense(amount: d("3.27"), date: date(24), note: MerchantKey.namelessTitle, category: nil)
        booked.externalID = "t2"
        booked.source = "bank"
        booked.needsReview = true
        context.insert(booked)
        sync("96.73", [old, tx("t2", "3.27", 24)], day: 24)
        XCTAssertEqual(expenses.count, 0)
    }

    func testDeletingYourAnswerDoesNotAskAgain() throws {
        gaps = .shared
        let old = tx("t1", "10", 20)
        sync("100", [old], day: 21)
        sync("96.73", [old], day: 22)
        let expense = Expense(amount: d("3.27"), date: date(22), note: "Albert Heijn", category: nil)
        context.insert(expense)
        gaps.assign(try XCTUnwrap(gaps.toAsk(expenses: []).first), to: expense)
        PaymentActions.delete(expense, context: context)
        XCTAssertEqual(asked, [])
    }

    func testDismissedAndReopened() throws {
        let old = tx("t1", "10", 20)
        sync("100", [old], day: 21)
        sync("96.73", [old], day: 22)
        let gap = try XCTUnwrap(gaps.toAsk(expenses: expenses).first)
        gaps.dismiss(gap)
        XCTAssertEqual(asked, [])
        gaps.reopen(gap)
        XCTAssertEqual(asked, [d("3.27")])
        XCTAssertEqual(BalanceGaps(defaults: storage).trails, gaps.trails)
    }

    func testBanksThatSayWhoWasPaidAreLeftAlone() {
        let old = tx("t1", "10", 20, name: "Albert Heijn")
        sync("100", [old], day: 21)
        sync("90", [old], day: 22)
        XCTAssertEqual(asked, [])
        XCTAssertTrue(gaps.trails.isEmpty)
    }
}
