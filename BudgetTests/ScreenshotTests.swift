import SwiftData
import SwiftUI
import XCTest
@testable import Budget

/// Saves pictures of a few screens, with made-up data, to look at after a build. Only runs where
/// SCREENSHOT_DIR is set (the "Build & test" workflow, which keeps them as an artifact).
@MainActor
final class ScreenshotTests: XCTestCase {
    private var folder: URL!
    private var context: ModelContext!
    private var container: ModelContainer!
    private var dinner: Expense!
    private var shopping: Expense!
    private var together: Expense!

    override func setUp() async throws {
        guard let path = ProcessInfo.processInfo.environment["SCREENSHOT_DIR"], !path.isEmpty else {
            throw XCTSkip("No SCREENSHOT_DIR")
        }
        folder = URL(fileURLWithPath: path)
        let configuration = ModelConfiguration(isStoredInMemoryOnly: true)
        container = try ModelContainer(for: BudgetApp.schema, configurations: [configuration])
        TestContainers.all.append(container)
        context = container.mainContext
        try fill()
    }

    private func fill() throws {
        let day: TimeInterval = 86_400
        let period = PeriodManager.createPeriod(start: Calendar.current.startOfDay(for: .now.addingTimeInterval(-20 * day)),
                                                end: Calendar.current.startOfDay(for: .now.addingTimeInterval(11 * day)),
                                                checkedIn: true, context: context)
        func category(_ name: String, _ icon: String, _ color: String, _ budget: Decimal, _ order: Int) -> BudgetCategory {
            let item = BudgetCategory(name: name, icon: icon, colorName: color, budget: budget, sortOrder: order)
            context.insert(item)
            PeriodManager.setBudget(budget, for: item, in: period, context: context)
            return item
        }
        let groceries = category("Groceries", "cart", "green", 400, 0)
        let food = category("Eating out", "fork.knife", "orange", 150, 1)
        let gifts = category("Gifts", "gift", "pink", 1250, 2)
        func spend(_ amount: String, _ name: String, _ category: BudgetCategory?, _ daysAgo: Double) -> Expense {
            let item = Expense(amount: d(amount), date: .now.addingTimeInterval(-daysAgo * day), note: name, category: nil)
            context.insert(item)
            item.category = category
            return item
        }
        for week in 0..<3 {
            _ = spend("84.35", "Supermarket", groceries, Double(week * 7) + 1)
        }
        shopping = spend("64.20", "Department store", groceries, 2)
        shopping.setParts([(gifts, d("25"))], context: context)
        together = spend("75", "Dinner for two", food, 5)
        together.setAlso([gifts])
        _ = spend("12.50", "Kiosk", nil, 3)
        dinner = spend("200", "Group dinner", food, 4)
        dinner.splitOthers = 9
        for index in 1...6 {
            let payment = IncomingPayment(externalID: "in-\(index)", name: "Person \(index)", amount: 20,
                                          date: .now.addingTimeInterval(-3 * day), accountName: "Current account", details: "")
            context.insert(payment)
            if index <= 3 {
                IncomingPayments.set(payment, to: .payback, expense: dinner, context: context)
            }
        }
        let bank = BankConnection(sessionID: "s1", bankName: "First Bank", bankCountry: "NL",
                                  validUntil: .now.addingTimeInterval(90 * day))
        context.insert(bank)
        try context.save()
    }

    /// Shows a screen in a window of its own and saves what it looks like.
    private func save(_ name: String, height: CGFloat = 874, dark: Bool = false, _ view: some View) throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: height)
        window.overrideUserInterfaceStyle = dark ? .dark : .light
        window.rootViewController = UIHostingController(rootView: view.modelContainer(container))
        window.makeKeyAndVisible()
        RunLoop.main.run(until: .now.addingTimeInterval(1.5))
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        window.isHidden = true
        window.rootViewController = nil
        try XCTUnwrap(image.pngData()).write(to: folder.appendingPathComponent(name + ".png"))
    }

    func testScreens() throws {
        try save("1-home", height: 1500, MainView())
        try save("2-transactions", height: 1300, ExpensesView(showingAdd: .constant(false)))
        try save("3-shared", height: 1200, NavigationStack { SplitExpenseView(expense: dinner) })
        try save("4-parts", height: 1300, ExpenseFormView(expense: shopping))
        try save("4b-also", height: 1300, ExpenseFormView(expense: together))
        try save("5-money-in", height: 1200,
                 IncomingPaymentSheet(payment: try XCTUnwrap(context.fetch(FetchDescriptor<IncomingPayment>()).first { $0.needsCheck })))

        // The sync, by itself and pulled down.
        let progress = SyncProgress.shared
        progress.start(banks: [("s1", "First Bank"), ("s2", "Second Bank")], checksFixedCosts: true)
        progress.complete(SyncProgress.prepareID, detail: "Getting payments since 19 November")
        progress.follow(.bank(bankID: "s1", payments: 42, error: nil))
        progress.follow(.account(bankID: "s2", name: "Current account", index: 1, count: 2))
        try save("6-sync-button", MainView())
        try save("7-sync-details", SyncDetailsView())
        progress.cover()
        try save("8-sync-cover", MainView())
        try save("9-sync-cover-dark", dark: true, MainView())
        progress.follow(.bank(bankID: "s2", payments: 0, error: BankError.http(429, "")))
        progress.finish(added: 3)
        try save("10-sync-problem", MainView())
        progress.uncover()
    }
}
