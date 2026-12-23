import UIKit
import XCTest
@testable import Budget

@MainActor
final class IconCatalogTests: XCTestCase {
    private func symbols(_ query: String) -> [String] {
        IconCatalog.search(query).map(\.symbol)
    }

    func testThereAreManyIcons() {
        XCTAssertGreaterThan(IconCatalog.all.count, 300)
        XCTAssertEqual(Set(IconCatalog.all.map(\.symbol)).count, IconCatalog.all.count, "each icon once")
        for group in IconCatalog.groups {
            XCTAssertFalse(group.icons.isEmpty, group.name)
            XCTAssertNotNil(UIImage(systemName: group.symbol), group.symbol)
            XCTAssertEqual(Set(group.icons.map(\.symbol)).count, group.icons.count, group.name)
        }
    }

    func testSearchInEnglishAndDutch() {
        XCTAssertTrue(symbols("coffee").contains("cup.and.saucer"))
        XCTAssertTrue(symbols("koffie").contains("cup.and.saucer"))
        XCTAssertTrue(symbols("Vakantie").contains("airplane"))
        XCTAssertTrue(symbols("hond").contains("dog"))
        XCTAssertTrue(symbols("princess").contains("crown"))
        XCTAssertTrue(symbols("food drink").contains("cart"), "the group's name counts too")
        XCTAssertTrue(symbols("qqqqq").isEmpty)
        XCTAssertTrue(symbols("   ").isEmpty)
    }

    func testBestMatchesComeFirst() {
        // "car" is a word of the car, and only the start of "carrot" and "card".
        XCTAssertEqual(symbols("car").first, "car")
        let results = symbols("car")
        XCTAssertLessThan(try XCTUnwrap(results.firstIndex(of: "car")), try XCTUnwrap(results.firstIndex(of: "carrot")))
        // Every word has to match.
        XCTAssertEqual(Set(symbols("birthday cake")), ["birthday.cake"])
    }

    func testSuggestionsForAName() {
        XCTAssertTrue(IconCatalog.suggestions(for: "Weekend trips").map(\.symbol).contains("suitcase"))
        XCTAssertTrue(IconCatalog.suggestions(for: "Koffie & thee").map(\.symbol).contains("cup.and.saucer"))
        XCTAssertFalse(IconCatalog.suggestions(for: "Car").map(\.symbol).contains("creditcard"))
        XCTAssertTrue(IconCatalog.suggestions(for: "").isEmpty)
        XCTAssertEqual(CategoryFactory.icon(for: "Zxcv"), "tag")
        XCTAssertNotEqual(CategoryFactory.icon(for: "Kapper"), "tag")
    }

    func testEveryIconWorksInHomeAssistant() {
        for icon in IconCatalog.all where icon.symbol != "tag" && icon.symbol != "tooth" {
            XCTAssertNotEqual(TesseraCard.icon(for: icon.symbol), "tag", icon.symbol)
        }
    }
}
