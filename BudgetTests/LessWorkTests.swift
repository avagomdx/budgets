import XCTest
import SwiftData
@testable import Budget

/// Names, search, rules, trusted shops, undo, receipts and quick payments.
@MainActor
final class LessWorkTests: XCTestCase {
    private var context: ModelContext!
    private var groceries: BudgetCategory!
    private var fun: BudgetCategory!

    override func setUp() async throws {
        context = try makeTestContext()
        groceries = BudgetCategory(name: "Food shop", icon: "cart", colorName: "green", budget: 0, sortOrder: 0)
        fun = BudgetCategory(name: "Fun", icon: "star", colorName: "pink", budget: 0, sortOrder: 1)
        context.insert(groceries)
        context.insert(fun)
    }

    private func bank(_ name: String, _ amount: String, _ category: BudgetCategory? = nil, daysAgo: Int = 1,
                      toCheck: Bool = false) -> Expense {
        let date = Calendar.current.date(byAdding: .day, value: -daysAgo, to: .now)!
        let expense = Expense(amount: d(amount), date: date, note: name, category: nil)
        expense.source = "bank"
        expense.externalID = UUID().uuidString
        expense.needsReview = toCheck
        context.insert(expense)
        expense.category = category
        return expense
    }

    private func tx(_ id: String, _ amount: String, _ name: String) -> FetchedTransaction {
        FetchedTransaction(id: id, date: .now, amount: d(amount), isDebit: true, counterparty: name, accountName: "Main")
    }

    // MARK: Names

    func testNamesAreReadable() {
        XCTAssertEqual(NiceName.make("Energy Company N.V. Algemeen Doorlopend Incassant"), "Energy Company")
        XCTAssertEqual(NiceName.make("CCV*Bakery Corner"), "Bakery Corner")
        XCTAssertEqual(NiceName.make("GREEN MARKET 1234"), "Green Market")
        XCTAssertEqual(NiceName.make("HEMA EV123"), "HEMA")
        XCTAssertEqual(NiceName.make("Studio 54"), "Studio 54")
        XCTAssertEqual(NiceName.make("BV"), "BV")
        XCTAssertEqual(NiceName.make("J. de Vries"), "J. de Vries")
    }

    func testYourNameCountsForTheWholeShop() {
        let first = bank("GREEN MARKET 1234", "5")
        let second = bank("GREEN MARKET 1234", "6")
        let other = bank("Bakery", "7")
        PaymentActions.rename(first, to: "Market", context: context)
        XCTAssertEqual([first.title, second.title, other.title], ["Market", "Market", "Bakery"])

        _ = BankSync.addForReview([tx("n", "8", "GREEN MARKET 1234")], ownIBANs: [], context: context)
        let new = try? context.fetch(FetchDescriptor<Expense>()).first { $0.externalID == "n" }
        XCTAssertEqual(new?.title, "Market")
        XCTAssertEqual(new?.accountName, "Main")

        PaymentActions.rename(second, to: "Green Market", context: context)
        XCTAssertEqual(first.shownName, "")
    }

    // MARK: Search

    func testSearchFindsAmountsNamesAndNotes() {
        let expense = bank("GREEN MARKET", "3.27", groceries)
        expense.memo = "for the party"
        for query in ["3,27", "3.27", "3.2", "€ 3", "green", "party", "food"] {
            XCTAssertTrue(expense.matches(query), query)
        }
        for query in ["3,28", "27", "bakery"] {
            XCTAssertFalse(expense.matches(query), query)
        }
    }

    func testFilter() {
        let expense = bank("Shop", "5", groceries)
        expense.accountName = "Main"
        var filter = PaymentFilter()
        XCTAssertFalse(filter.isOn)
        filter.category = groceries
        XCTAssertTrue(filter.allows(expense))
        filter.account = "Other"
        XCTAssertFalse(filter.allows(expense))
        filter = PaymentFilter(category: nil, account: PaymentFilter.cash)
        XCTAssertFalse(filter.allows(expense))
    }

    // MARK: Rules

    private func rule(_ pattern: String, _ category: BudgetCategory, _ limit: CategoryRule.Limit = .any,
                      _ amount: String = "0") -> CategoryRule {
        let rule = CategoryRule(pattern: pattern)
        context.insert(rule)
        rule.category = category
        rule.limit = limit
        rule.limitMoney = d(amount)
        return rule
    }

    func testRulesWithAnAmountGoFirst() {
        let rules = [rule("station shop", groceries), rule("station", fun, .over, "50")]
        func category(_ amount: String?) -> String? {
            AutoCategory.rule(for: "Station Shop 12", amount: amount.map { d($0) }, in: rules)?.category?.name
        }
        XCTAssertEqual(category("10"), "Food shop")
        XCTAssertEqual(category("50"), "Food shop")
        XCTAssertEqual(category("50.01"), "Fun")
        XCTAssertEqual(category(nil), "Food shop")
    }

    // MARK: Trusted shops

    func testTrustedShopIsCheckedByItselfUnlessItIsMuchMore() throws {
        for amount in ["20", "35"] { _ = bank("Green Market", amount, groceries) }
        rule("green market", groceries).isTrusted = true

        let toCheck = BankSync.addForReview([tx("a", "40", "Green Market"), tx("b", "120", "Green Market"),
                                             tx("c", "9", "Bakery Corner")], ownIBANs: [], context: context)

        XCTAssertEqual(toCheck, 2)
        let added = try context.fetch(FetchDescriptor<Expense>())
        XCTAssertEqual(added.first { $0.externalID == "a" }?.needsReview, false)
        XCTAssertEqual(added.first { $0.externalID == "a" }?.category?.name, "Food shop")
        XCTAssertEqual(added.first { $0.externalID == "b" }?.needsReview, true)
        XCTAssertEqual(added.first { $0.externalID == "c" }?.needsReview, true)
    }

    func testTrustIsOfferedTheThirdTime() {
        UserDefaults.standard.removeObject(forKey: "trustDeclinedShops")
        _ = bank("Green Market", "20", groceries, daysAgo: 9)
        let second = bank("Green Market", "20", groceries, daysAgo: 5)
        XCTAssertNil(ShopTrust.offer(after: second, context: context))
        let third = bank("Green Market", "20", groceries, daysAgo: 1, toCheck: true)
        let offer = ShopTrust.offer(after: third, context: context)
        XCTAssertEqual(offer?.count, 3)

        ShopTrust.accept(offer!, context: context)
        XCTAssertNil(ShopTrust.offer(after: third, context: context))
        let moved = bank("Green Market", "20", fun, daysAgo: 0)
        XCTAssertNil(ShopTrust.offer(after: moved, context: context))
    }

    // MARK: Undo

    func testUndoPutsEverythingBack() throws {
        let expense = bank("Green Market", "30", groceries)
        expense.memo = "party"
        expense.setParts([(fun, d("10"))], context: context)
        expense.splitOthers = 2
        let payback = IncomingPayment(externalID: "in", name: "Friend", amount: 10, date: .now, accountName: "", details: "")
        context.insert(payback)
        IncomingPayments.set(payback, to: .payback, expense: expense, context: context)
        let id = expense.externalID

        PaymentActions.delete([expense], context: context)
        XCTAssertTrue(try context.fetch(FetchDescriptor<Expense>()).isEmpty)
        XCTAssertTrue(BankSync.dismissedValues.contains(id))

        Toast.shared.runAction()

        let back = try XCTUnwrap(context.fetch(FetchDescriptor<Expense>()).first)
        XCTAssertEqual(back.externalID, id)
        XCTAssertEqual(back.memo, "party")
        XCTAssertEqual(back.sortedParts.map(\.money), [d("10")])
        XCTAssertEqual(back.repaidMoney, d("10"))
        XCTAssertEqual(payback.expense?.externalID, id)
        XCTAssertFalse(BankSync.dismissedValues.contains(id))
    }

    func testChangingSeveralAtOnceAndBack() {
        let items = [bank("A shop", "1", groceries), bank("B shop", "2", nil, toCheck: true)]
        PaymentActions.setCategory(fun, for: items, context: context)
        XCTAssertEqual(items.map { $0.category?.name }, ["Fun", "Fun"])
        XCTAssertFalse(items[1].needsReview)
        Toast.shared.runAction()
        XCTAssertEqual(items.map { $0.category?.name }, ["Food shop", nil])
        XCTAssertTrue(items[1].needsReview)
    }

    // MARK: Receipts

    func testReceiptTotal() {
        XCTAssertEqual(ReceiptText.total(in: ["Bread 2,49", "Subtotaal 14,98", "BTW 9% 1,24", "TOTAAL 12,98", "Contant 20,00", "Terug 7,02"]), d("12.98"))
        XCTAssertEqual(ReceiptText.total(in: ["Te betalen EUR 1.234,56"]), d("1234.56"))
        XCTAssertEqual(ReceiptText.total(in: ["Coffee 3.20", "Cake 4.10"]), d("4.10"))
        XCTAssertNil(ReceiptText.total(in: ["12-05-2026 14:27", "Thank you"]))
    }

    func testReceiptRowsJoinWhatIsOnOneLine() {
        func piece(_ text: String, _ x: CGFloat, _ y: CGFloat) -> ReceiptScanner.Piece {
            .init(text: text, box: CGRect(x: x, y: y, width: 0.2, height: 0.03))
        }
        XCTAssertEqual(ReceiptScanner.rows([piece("12,50", 0.7, 0.401), piece("Milk", 0.1, 0.6), piece("TOTAAL", 0.1, 0.4)]),
                       ["Milk", "TOTAAL 12,50"])
    }

    // MARK: Quick payments

    func testQuickPaymentsAreTheOnesYouRepeat() {
        func typed(_ note: String, _ amount: String, _ daysAgo: Int) -> Expense {
            let date = Calendar.current.date(byAdding: .day, value: -daysAgo, to: .now)!
            let expense = Expense(amount: d(amount), date: date, note: note, category: nil)
            context.insert(expense)
            expense.category = fun
            expense.paymentMethod = "cash"
            return expense
        }
        let items = [typed("Coffee", "2.50", 1), typed("coffee", "2.50", 4), typed("Parking", "3", 2),
                     typed("Market", "10", 1), typed("Market", "10", 2), typed("Market", "10", 3),
                     typed("Old", "4", 200), typed("Old", "4", 201), bank("Coffee", "2.50", fun)]
        let result = QuickPayment.suggestions(from: items)
        XCTAssertEqual(result.map(\.amount), [d("10"), d("2.50")])
        XCTAssertTrue(result.allSatisfy(\.isCash))
    }
}
