import XCTest
import SwiftData
@testable import Budget

@MainActor
final class HomeAssistantTests: XCTestCase {
    // MARK: Tessera card parts

    func testPartJoinsFieldsAndDropsEmptyTrailingOnes() {
        XCTAssertEqual(TesseraCard.part("value", value: "312", unit: "€", label: "Left to spend",
                                        colour: "green", icon: "wallet"),
                       "value|312|€|Left to spend|green|wallet")
        XCTAssertEqual(TesseraCard.part("value", value: "3", label: "To check"), "value|3||To check")
        XCTAssertEqual(TesseraCard.part("bar", value: "120", unit: "€", label: "Groceries", colour: "green",
                                        icon: "cart", range: (0, 400)),
                       "bar|120|€|Groceries|green|cart|0|400")
    }

    func testPartStaysWithin48Bytes() {
        let part = TesseraCard.part("bar", value: "1234", unit: "€", label: "Boodschappen en drogisterij-artikelen",
                                    colour: "orange", icon: "silverware-fork-knife", range: (0, 1500))
        XCTAssertLessThanOrEqual(part.utf8.count, TesseraCard.maxBytes)
        XCTAssertTrue(part.hasPrefix("bar|1234|€|Boodschap"))
        XCTAssertTrue(part.hasSuffix("|0|1500"))
    }

    func testPartRemovesTheFieldSeparatorFromNames() {
        XCTAssertEqual(TesseraCard.part("value", value: "1", label: "A|B"), "value|1||A/B")
    }

    func testBudgetsCardShowsAtMostEightLargestBudgets() {
        let categories = (1...10).map { index in
            HomeAssistantSnapshot.Category(name: "C\(index)", icon: "tag", budget: Double(index * 10),
                                           spent: 5, left: Double(index * 10 - 5), percent: 10)
        }
        let parts = TesseraCard.budgets(categories, currency: "€")
        XCTAssertEqual(parts.count, 8)
        XCTAssertFalse(parts.contains { $0.contains("|C1|") || $0.contains("|C2|") })
    }

    func testColourFollowsHowMuchIsUsed() {
        XCTAssertEqual(TesseraCard.colour(used: 50), "green")
        XCTAssertEqual(TesseraCard.colour(used: 80), "orange")
        XCTAssertEqual(TesseraCard.colour(used: 101), "red")
        XCTAssertEqual(TesseraCard.icon(for: "fork.knife"), "silverware-fork-knife")
        XCTAssertEqual(TesseraCard.icon(for: "unknown.symbol"), "tag")
    }

    // MARK: Webhook address

    func testWebhookURL() {
        XCTAssertEqual(HomeAssistant.webhookURL(base: "http://homeassistant.local:8123/", id: "budget_ab")?.absoluteString,
                       "http://homeassistant.local:8123/api/webhook/budget_ab")
        XCTAssertEqual(HomeAssistant.webhookURL(base: " 192.168.1.10:8123 ", id: "x")?.absoluteString,
                       "http://192.168.1.10:8123/api/webhook/x")
        XCTAssertNil(HomeAssistant.webhookURL(base: "", id: "x"))
        XCTAssertNil(HomeAssistant.webhookURL(base: "ftp://example.com", id: "x"))
        XCTAssertNil(HomeAssistant.webhookURL(base: "http://example.com", id: ""))
    }

    func testMadeWebhookIDsDiffer() {
        let first = HomeAssistant.makeWebhookID()
        XCTAssertTrue(first.hasPrefix("budget_"))
        XCTAssertEqual(first.count, 7 + 32)
        XCTAssertNotEqual(first, HomeAssistant.makeWebhookID())
    }

    func testConfigurationContainsWebhookAndSensors() {
        let yaml = HomeAssistantSnapshot.configurationYAML(webhookID: "budget_123", localOnly: false, currency: "EUR")
        XCTAssertTrue(yaml.contains("webhook_id: budget_123"))
        XCTAssertTrue(yaml.contains("local_only: false"))
        XCTAssertTrue(yaml.contains("unique_id: budget_left_to_spend\n"))
        XCTAssertTrue(yaml.contains("elements: \"{{ trigger.json.tessera.budgets }}\""))
        XCTAssertTrue(yaml.contains("\n      - name: Budget per day\n"))
    }

    // MARK: The summary

    func testSnapshotOfTheCurrentPeriod() throws {
        let context = try makeTestContext()
        let calendar = Calendar.current
        let now = Date.now
        let start = calendar.date(byAdding: .day, value: -10, to: calendar.startOfDay(for: now))!
        let end = calendar.date(byAdding: .day, value: 20, to: calendar.startOfDay(for: now))!

        let groceries = BudgetCategory(name: "Groceries", icon: "cart", colorName: "green", budget: 0, sortOrder: 0)
        context.insert(groceries)
        let period = PeriodManager.createPeriod(start: start, end: end, checkedIn: true, context: context)
        let salary = IncomeEntry(name: "Salary", amount: 2000, isExtra: false, date: start, sortOrder: 0, sourceKey: "")
        context.insert(salary)
        salary.period = period
        let rent = PeriodFixedCost(name: "Rent", amount: 900, isSavings: false, sortOrder: 0, templateKey: "", detail: "")
        context.insert(rent)
        rent.period = period
        PeriodManager.setBudget(400, for: groceries, in: period, context: context)
        let expense = Expense(amount: 100, date: now, note: "Shop", category: nil)
        context.insert(expense)
        expense.category = groceries
        let unchecked = Expense(amount: 20, date: now, note: "Bank", category: nil)
        unchecked.needsReview = true
        context.insert(unchecked)
        try context.save()

        let snapshot = HomeAssistantSnapshot.make(context: context, now: now)
        XCTAssertTrue(snapshot.hasPeriod)
        XCTAssertEqual(snapshot.income, 2000)
        XCTAssertEqual(snapshot.fixedCosts, 900)
        XCTAssertEqual(snapshot.spent, 120)
        XCTAssertEqual(snapshot.leftToSpend, 980)
        XCTAssertEqual(snapshot.daysLeft, 20)
        XCTAssertEqual(snapshot.perDay, 49)
        XCTAssertEqual(snapshot.toCheck, 1)
        XCTAssertEqual(snapshot.categories.count, 1)
        XCTAssertEqual(snapshot.categories.first?.left, 300)
        XCTAssertEqual(snapshot.categories.first?.percent, 25)
        XCTAssertEqual(snapshot.tessera.budgets, ["bar|100|\(AppFormat.currencySymbol)|Groceries|green|cart|0|400"])
        XCTAssertLessThanOrEqual(snapshot.tessera.overview.count, TesseraCard.maxParts)
        XCTAssertTrue(snapshot.tessera.overview.allSatisfy { $0.utf8.count <= TesseraCard.maxBytes })

        // The same numbers a minute later give the same hash, so they aren't sent again.
        let later = HomeAssistantSnapshot.make(context: context, now: now.addingTimeInterval(60))
        XCTAssertEqual(snapshot.contentHash, later.contentHash)

        let json = try JSONSerialization.jsonObject(with: snapshot.json()) as? [String: Any]
        XCTAssertEqual(json?["left_to_spend"] as? Double, 980)
        XCTAssertNotNil(json?["tessera"] as? [String: Any])
    }

    func testSnapshotWithoutPeriod() throws {
        let context = try makeTestContext()
        let snapshot = HomeAssistantSnapshot.make(context: context)
        XCTAssertFalse(snapshot.hasPeriod)
        XCTAssertEqual(snapshot.tessera.overview, [])
    }
}
