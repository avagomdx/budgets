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

    func testOverviewShowsWhatHomeShows() {
        let numbers = TesseraCard.Overview(leftAtPayday: 412, leftToSpend: 533, perDay: 36, daysLeft: 15, daysTotal: 31,
                                           bank: 600, cash: 29, moneyNow: 629, splitMoney: true,
                                           stillGoingOut: 120, restOfBudgets: 97, toCheck: 0)
        let parts = TesseraCard.overview(numbers, currency: "€")
        XCTAssertTrue(parts.first?.hasPrefix("value|412,00|€|Left at payday|green") ?? false)
        XCTAssertTrue(parts.contains("value|600,00|€|Bank|blue|bank"))
        XCTAssertTrue(parts.contains("value|29,00|€|Cash|mint|cash"))
        XCTAssertTrue(parts.contains { $0.hasPrefix("value|120,00|€|Still going out|orange") })
        XCTAssertTrue(parts.contains("value|15|days|To payday|blue|calendar-clock"))  // a plain number
        XCTAssertTrue(parts.allSatisfy { $0.utf8.count <= TesseraCard.maxBytes })
        XCTAssertTrue(parts.contains { $0.hasPrefix("value|97,00|€|Rest of budgets|purple") })
        XCTAssertFalse(parts.contains { $0.contains("To check") })  // only when there's something to check
        XCTAssertFalse(parts.contains { $0.contains("Money now") })

        var together = numbers
        together.splitMoney = false
        together.toCheck = 2
        let other = TesseraCard.overview(together, currency: "€")
        XCTAssertTrue(other.contains("value|629,00|€|Money now|blue|bank"))
        XCTAssertTrue(other.contains { $0.hasPrefix("value|2||To check") })
        XCTAssertLessThanOrEqual(other.count, TesseraCard.maxParts)

        // Money not known yet: what's left to spend instead.
        var unknown = numbers
        unknown.leftAtPayday = nil
        XCTAssertEqual(TesseraCard.overview(unknown, currency: "€").first, "value|533,00|€|Left to spend|green|wallet")
    }

    func testTransactionRows() {
        let items = [
            HomeAssistantSnapshot.Transaction(date: "2026-12-06", name: "Albert Heijn", amount: 23.45,
                                              category: "Groceries", icon: "cart", cash: false, toCheck: false),
            HomeAssistantSnapshot.Transaction(date: "2026-12-05", name: "Shell Station Amsterdam Zuidas Noord",
                                              amount: 61, category: "Fuel", icon: "gas-station", cash: false,
                                              toCheck: true),
        ]
        let rows = TesseraCard.transactions(items, colours: ["Groceries": "teal"], currency: "€")
        XCTAssertEqual(rows.first, "row|23,45|€|6 Dec Albert Heijn|mint|cart")
        XCTAssertTrue(rows[1].hasPrefix("row|61,00|€|5 Dec Shell"))
        XCTAssertTrue(rows[1].contains("|orange"))  // still to check
        XCTAssertTrue(rows.allSatisfy { $0.utf8.count <= TesseraCard.maxBytes })
        XCTAssertEqual(DateFormatting.shortDay("2026-01-31"), "31 Jan")
        XCTAssertEqual(DateFormatting.shortDay("nonsense"), "nonsense")
    }

    func testSectionCards() {
        let numbers = TesseraCard.Overview(leftAtPayday: 270, leftToSpend: 533, perDay: 43, daysLeft: 14, daysTotal: 31,
                                           bank: 500, cash: 30, moneyNow: 530, splitMoney: true,
                                           stillGoingOut: 129, restOfBudgets: 329, toCheck: 0)
        XCTAssertEqual(TesseraCard.money(numbers, currency: "€"), [
            "value|500,00|€|Bank|blue|bank", "value|30,00|€|Cash|mint|cash", "value|530,00|€|Total|green|wallet",
        ])
        let payday = TesseraCard.payday(numbers, currency: "€")
        XCTAssertTrue(payday[0].hasPrefix("value|270,00|€|Left at payday|green"))
        XCTAssertEqual(Array(payday.dropFirst()), [
            "value|43,00|€|Per day|blue|calendar-today", "value|14|days|To payday|blue|calendar-clock",
        ])
        XCTAssertEqual(TesseraCard.goingOut(numbers, currency: "€").count, 3)

        var unknown = numbers
        unknown.moneyNow = nil
        XCTAssertEqual(TesseraCard.money(unknown, currency: "€"), ["text|Fill in your money in Budget"])

        XCTAssertTrue(HomeAssistantSensors.entityIDs().contains("sensor.budget_money"))
        XCTAssertTrue(HomeAssistantSensors.entityIDs().contains("sensor.budget_until_payday"))
        XCTAssertEqual(HomeAssistantSensors.slug("Card transactions 1"), "card_transactions_1")
    }

    func testAmountsHaveCentsAndADecimalComma() {
        XCTAssertEqual(TesseraCard.amount(1234.5), "1234,50")
        XCTAssertEqual(TesseraCard.amount(0.07), "0,07")
        XCTAssertEqual(TesseraCard.amount(-308.456), "-308,46")
        XCTAssertEqual(TesseraCard.budgetAmount(300), "300")
        XCTAssertEqual(TesseraCard.budgetAmount(299.5), "299,50")
        // The whole name without the icon beats a cut-off name with it.
        XCTAssertEqual(TesseraCard.part("value", value: "1234,56", unit: "€", label: "Left at payday",
                                        colour: "green", icon: "check-circle"),
                       "value|1234,56|€|Left at payday|green")
    }

    func testColourFollowsHowMuchIsUsed() {
        XCTAssertEqual(TesseraCard.colour(used: 50), "green")
        XCTAssertEqual(TesseraCard.colour(used: 80), "orange")
        XCTAssertEqual(TesseraCard.colour(used: 101), "red")
        XCTAssertEqual(TesseraCard.icon(for: "fork.knife"), "silverware-fork-knife")
        XCTAssertEqual(TesseraCard.icon(for: "unknown.symbol"), "tag")
    }

    // MARK: Addresses

    func testURL() {
        XCTAssertEqual(HomeAssistant.url(base: "http://homeassistant.local:8123/", path: "/api/webhook/ab")?.absoluteString,
                       "http://homeassistant.local:8123/api/webhook/ab")
        XCTAssertEqual(HomeAssistant.url(base: " 192.168.1.10:8123 ", path: "/api/mobile_app/registrations")?.absoluteString,
                       "http://192.168.1.10:8123/api/mobile_app/registrations")
        XCTAssertNil(HomeAssistant.url(base: "", path: "/x"))
        XCTAssertNil(HomeAssistant.url(base: "ftp://example.com", path: "/x"))
    }

    // MARK: Logging in

    func testLoginURL() throws {
        let login = try XCTUnwrap(HomeAssistant.login(base: "http://homeassistant.local:8123"))
        XCTAssertEqual(login.url.host, "homeassistant.local")
        XCTAssertEqual(login.url.path, "/auth/authorize")
        let items = URLComponents(url: login.url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        XCTAssertEqual(value("client_id"), HomeAssistant.clientID)
        XCTAssertEqual(value("redirect_uri"), HomeAssistant.redirectURI)
        XCTAssertEqual(value("state"), login.state)
        XCTAssertEqual(value("code_challenge_method"), "S256")
        XCTAssertFalse(value("code_challenge")?.isEmpty ?? true)
        // Home Assistant accepts the callback page without looking it up: same host as the client ID.
        XCTAssertEqual(URL(string: HomeAssistant.clientID)?.host, URL(string: HomeAssistant.redirectURI)?.host)
        XCTAssertNotEqual(login.state, HomeAssistant.login(base: "http://homeassistant.local:8123")?.state)
    }

    func testBase64URL() {
        XCTAssertEqual(Data([0xfb, 0xff, 0xfe]).base64URLEncoded, "-__-")
        XCTAssertEqual(Data([0x61]).base64URLEncoded, "YQ")
    }

    // MARK: Sensors

    func testSensorsFromSummary() {
        let summary: [String: Any] = [
            "currency": "EUR", "left_to_spend": 612.5, "per_day": 41, "spent": 1288, "days_left": 15,
            "to_check": 3, "period": "20 Nov – 19 Dec", "updated": "2026-12-06T12:00:00+01:00",
            "categories": [["name": "Groceries"]],
            "tessera": ["overview": ["value|612|€|Left to spend|green|wallet"], "budgets": [String](), "goals": [String]()],
        ]
        let sensors = HomeAssistantSensors.make(from: summary)
        XCTAssertEqual(sensors.count, HomeAssistantSensors.entityIDs().count)
        func sensor(_ id: String) -> [String: Any]? { sensors.first { $0["unique_id"] as? String == id } }

        let left = sensor("left_to_spend")
        XCTAssertEqual(left?["state"] as? Double, 612.5)
        XCTAssertEqual(left?["unit_of_measurement"] as? String, "EUR")
        XCTAssertEqual(left?["device_class"] as? String, "monetary")
        XCTAssertEqual((left?["attributes"] as? [String: Any])?["period"] as? String, "20 Nov – 19 Dec")
        XCTAssertNotNil((left?["attributes"] as? [String: Any])?["categories"] as? [[String: Any]])

        // Not known (no bank, too early for a forecast): unavailable instead of 0.
        XCTAssertEqual(sensor("money_now")?["state"] as? String, "unavailable")
        XCTAssertEqual(sensor("left_at_payday")?["state"] as? String, "unavailable")

        let card = sensor("card_overview")
        XCTAssertEqual((card?["attributes"] as? [String: Any])?["elements"] as? [String],
                       ["value|612|€|Left to spend|green|wallet"])
        XCTAssertEqual(card?["state"] as? String, "2026-12-06T12:00:00+01:00")

        // An update carries no name or unit (Home Assistant rejects those there).
        let update = HomeAssistantSensors.update(left ?? [:])
        XCTAssertNil(update["name"])
        XCTAssertNil(update["unit_of_measurement"])
        XCTAssertEqual(update["unique_id"] as? String, "left_to_spend")
        XCTAssertTrue(JSONSerialization.isValidJSONObject(["type": "update_sensor_states",
                                                           "data": sensors.map(HomeAssistantSensors.update)]))
    }

    func testNotRegisteredSensorsAreFound() {
        let answer: [String: Any] = [
            "spent": ["success": true],
            "per_day": ["success": false, "error": ["code": "not_registered", "message": "not registered"]],
            "to_check": ["success": false, "error": ["code": "invalid_format", "message": "bad"]],
        ]
        XCTAssertEqual(HomeAssistantSensors.notRegistered(in: answer), ["per_day"])
        XCTAssertEqual(HomeAssistantSensors.notRegistered(in: nil), [])
    }

    func testEntityIDs() {
        XCTAssertTrue(HomeAssistantSensors.entityIDs().contains("sensor.budget_card_overview"))
        XCTAssertTrue(HomeAssistantSensors.entityIDs().contains("sensor.budget_left_to_spend"))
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
        XCTAssertEqual(snapshot.tessera.budgets, ["bar|100,00|/ 400 \(AppFormat.currencySymbol)|Groceries|green|cart|0|400"])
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
