import XCTest
import SwiftData
@testable import Budget

@MainActor
final class CategoriserTests: XCTestCase {
    private var context: ModelContext!
    private var groceries: BudgetCategory!
    private var dining: BudgetCategory!
    private var transport: BudgetCategory!
    private var travel: BudgetCategory!

    override func setUp() async throws {
        context = try makeTestContext()
        groceries = BudgetCategory(name: "Groceries", icon: "cart", colorName: "green", budget: 0, sortOrder: 0)
        transport = BudgetCategory(name: "Transport", icon: "car", colorName: "blue", budget: 0, sortOrder: 1)
        travel = BudgetCategory(name: "Travel", icon: "airplane", colorName: "teal", budget: 0, sortOrder: 2)
        dining = BudgetCategory(name: "Dining out", icon: "fork.knife", colorName: "orange", budget: 0, sortOrder: 3)
        for category in [groceries!, transport!, travel!, dining!] { context.insert(category) }
    }

    private var categories: [BudgetCategory] { [groceries, transport, travel, dining] }

    func testKnownShopIsLikely() {
        let result = AutoCategory.classify(text: "ALBERT HEIJN 1234 AMSTERDAM", in: categories)
        XCTAssertEqual(result?.category.name, "Groceries")
        XCTAssertEqual(result?.confidence, .likely)
    }

    func testMerchantCodeFindsAnUnknownShop() {
        let result = AutoCategory.classify(text: "Tankstation De Vaart BV", mcc: "5541", in: categories)
        XCTAssertEqual(result?.category.name, "Transport")
        XCTAssertEqual(result?.confidence, .likely)
    }

    func testBroadMerchantCodeIsUnsure() {
        let food = AutoCategory.classify(text: "Toko Sari", mcc: "5499", in: categories)
        XCTAssertEqual(food?.category.name, "Groceries")
        XCTAssertEqual(food?.confidence, .unsure)
    }

    func testGeneralWordIsUnsure() {
        let result = AutoCategory.classify(text: "Cafe De Zwaan", in: categories)
        XCTAssertEqual(result?.category.name, "Dining out")
        XCTAssertEqual(result?.confidence, .unsure)
    }

    func testFuelGoesToAFuelCategoryWhenYouHaveOne() {
        let fuel = BudgetCategory(name: "Fuel", icon: "fuelpump", colorName: "red", budget: 0, sortOrder: 4)
        context.insert(fuel)
        let withFuel = categories + [fuel]
        XCTAssertEqual(AutoCategory.classify(text: "SHELL 1234 UTRECHT", in: withFuel)?.category.name, "Fuel")
        XCTAssertEqual(AutoCategory.classify(text: "Tankstation De Vaart", mcc: "5541", in: withFuel)?.category.name, "Fuel")
        // Public transport and parking stay in Transport.
        XCTAssertEqual(AutoCategory.classify(text: "NS Groep", in: withFuel)?.category.name, "Transport")
        // Without a fuel category, fuel goes to Transport.
        XCTAssertEqual(AutoCategory.classify(text: "SHELL 1234 UTRECHT", in: categories)?.category.name, "Transport")
    }

    func testFlightGoesToTravelNotTransport() {
        XCTAssertEqual(AutoCategory.classify(text: "KLM Royal Dutch Airlines", in: categories)?.category.name, "Travel")
    }

    func testYourRuleIsCertainAndShortRulesMatchWholeWords() {
        let rule = CategoryRule(pattern: "ah")
        context.insert(rule)
        rule.category = groceries
        XCTAssertEqual(AutoCategory.classify(text: "AH to go 5520", in: categories, rules: [rule])?.confidence, .certain)
        // "ah" inside "Sarah" isn't the rule.
        XCTAssertNotEqual(AutoCategory.classify(text: "Sarah de Vries", in: categories, rules: [rule])?.confidence, .certain)
    }

    func testShopYouCategorisedBeforeIsCertain() {
        let result = AutoCategory.classify(text: "Toko Sari", in: categories, remembered: ["toko sari": dining])
        XCTAssertEqual(result?.category.name, "Dining out")
        XCTAssertEqual(result?.confidence, .certain)
    }

    func testNothingFound() {
        XCTAssertNil(AutoCategory.classify(text: "J. Jansen", in: categories))
    }
}

@MainActor
final class SpendingAnalysisTests: XCTestCase {
    /// These functions use the device's calendar, so the test dates do too.
    private func day(_ y: Int, _ m: Int, _ d: Int) -> Date {
        Calendar.current.date(from: DateComponents(year: y, month: m, day: d))!
    }

    func testPastPeriodsFollowThePayday() {
        let rule = PaydayRule(day: 20, saturday: .sameDay, sunday: .sameDay)
        let ranges = SpendingAnalysis.ranges(periods: [], count: 3, rule: rule, now: day(2026, 12, 4))
        XCTAssertEqual(ranges.map(\.start), [day(2026, 11, 20), day(2026, 10, 20), day(2026, 9, 20)])
        XCTAssertEqual(ranges.first?.end, day(2026, 12, 20))
        XCTAssertEqual(ranges.first?.isCurrent, true)
        XCTAssertEqual(ranges[1].end, day(2026, 11, 20))
    }

    func testMedianAndRounding() {
        XCTAssertEqual(SpendingAnalysis.median([d("300"), d("420"), d("380")]), d("380"))
        XCTAssertEqual(SpendingAnalysis.median([d("10"), d("20")]), d("15"))
        XCTAssertEqual(SpendingAnalysis.roundUp(d("381.20")), d("390"))
        XCTAssertEqual(SpendingAnalysis.roundUp(d("41")), d("45"))
        XCTAssertEqual(SpendingAnalysis.roundUp(d("45")), d("45"))
        XCTAssertEqual(SpendingAnalysis.roundUp(0), 0)
    }

    func testCoverageIsWhereEveryBusyAccountHasPayments() {
        func tx(_ account: String, _ date: Date) -> FetchedTransaction {
            FetchedTransaction(id: UUID().uuidString, date: date, amount: 1, isDebit: true, counterparty: "x",
                               accountName: account)
        }
        let abn = (0..<10).map { tx("ABN", day(2025, 12, 1 + $0)) }
        let revolut = (0..<10).map { tx("Revolut", day(2026, 9, 1 + $0)) }
        let savings = [tx("Savings", day(2026, 11, 30))]
        let start = SpendingHistory.coverageStart(of: abn + revolut + savings, requestedFrom: day(2024, 1, 1))
        XCTAssertEqual(start, day(2026, 9, 1))  // Revolut only goes back to September; the savings account doesn't count
    }
}

@MainActor
final class ShopTypeTests: XCTestCase {
    private var context: ModelContext!

    override func setUp() async throws {
        context = try makeTestContext()
        UserDefaults.standard.removeObject(forKey: MerchantCodes.choicesKey)
    }

    override func tearDown() async throws {
        UserDefaults.standard.removeObject(forKey: MerchantCodes.choicesKey)
    }

    func testYourShopTypeChoiceGoesBeforeTheBuiltInLists() {
        let transport = BudgetCategory(name: "Transport", icon: "car", colorName: "blue", budget: 0, sortOrder: 0)
        let car = BudgetCategory(name: "Vehicle costs", icon: "car", colorName: "red", budget: 0, sortOrder: 1)
        context.insert(transport)
        context.insert(car)
        let key = MerchantCodes.key(for: "5541")!
        MerchantCodes.setChoice(.category("Vehicle costs"), forKey: key)

        let result = AutoCategory.classify(text: "SHELL 1234", mcc: "5541", in: [transport, car])
        XCTAssertEqual(result?.category.name, "Vehicle costs")
        XCTAssertEqual(result?.confidence, .likely)
        // Without a code, the shop name decides as before.
        XCTAssertEqual(AutoCategory.classify(text: "SHELL 1234", in: [transport, car])?.category.name, "Transport")
    }

    func testAskMeMakesItUnsure() {
        let household = BudgetCategory(name: "Household", icon: "house", colorName: "brown", budget: 0, sortOrder: 0)
        context.insert(household)
        MerchantCodes.setChoice(.ask, forKey: MerchantCodes.key(for: "5311")!)

        let result = AutoCategory.classify(text: "HEMA Utrecht", mcc: "5311", in: [household])
        XCTAssertEqual(result?.category.name, "Household")
        XCTAssertEqual(result?.confidence, .unsure)
    }

    func testCodesOutsideEveryTypeAndRenaming() {
        XCTAssertEqual(MerchantCodes.key(for: "1234"), "code 1234")
        XCTAssertNil(MerchantCodes.key(for: ""))
        MerchantCodes.setChoice(.category("Fun"), forKey: "code 1234")
        MerchantCodes.renameCategory(from: "Fun", to: "Leisure")
        XCTAssertEqual(MerchantCodes.choice(forKey: "code 1234"), .category("Leisure"))
    }
}
