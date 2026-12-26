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

    override func tearDown() async throws {
        // Other tests start without a bank balance.
        UserDefaults.standard.removeObject(forKey: "bankBalancesByAccount")
        UserDefaults.standard.removeObject(forKey: "bankBalanceUpdated")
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
        let account = BankAccountLink(uid: "screenshot", iban: "", name: "Current account", currency: "EUR")
        context.insert(account)
        account.connection = bank
        // What's in the bank, so Home can say whether you'll make it.
        UserDefaults.standard.set(try JSONEncoder().encode(["screenshot": 2140.55]), forKey: "bankBalancesByAccount")
        UserDefaults.standard.set(Date.now.timeIntervalSince1970, forKey: "bankBalanceUpdated")

        for (name, amount) in [("Salary", d("3150")), ("Rent", d("940")), ("Energy", d("145")), ("Internet", d("42.50"))] {
            if name == "Salary" {
                let entry = IncomeEntry(name: name, amount: amount, isExtra: false, date: period.startDate,
                                        sortOrder: 0, sourceKey: "")
                context.insert(entry)
                entry.period = period
            } else {
                context.insert(FixedCostTemplate(name: name, amount: amount, frequency: .monthly, mode: .whenDue,
                                                 anchorDate: .now.addingTimeInterval(-15 * day), isSavings: false, sortOrder: 0))
            }
        }
        PeriodManager.addMissingDefaultFixedCosts(to: period, context: context)
        context.insert(PlannedPayment(name: "New glasses", amount: d("180"), date: .now.addingTimeInterval(5 * day)))
        for (name, icon, target, saved) in [("Summer holiday", "beach.umbrella", d("1500"), d("620")),
                                            ("New bike", "bicycle", d("800"), d("800"))] {
            let goal = SavingsGoal(name: name, targetAmount: target, deadline: nil, savedAmount: saved, linkedSavingsKey: "")
            goal.icon = icon
            if name == "Summer holiday" { goal.place = .counted }
            context.insert(goal)
        }
        try context.save()
    }

    /// Shows a screen in a window of its own and saves what it looks like.
    private func save(_ name: String, height: CGFloat = 874, dark: Bool = false, wait: TimeInterval = 1.5, _ view: some View) throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: height)
        window.overrideUserInterfaceStyle = dark ? .dark : .light
        window.rootViewController = UIHostingController(rootView: view.modelContainer(container))
        window.makeKeyAndVisible()
        RunLoop.main.run(until: .now.addingTimeInterval(wait))
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        window.isHidden = true
        window.rootViewController = nil
        try XCTUnwrap(image.pngData()).write(to: folder.appendingPathComponent(name + ".png"))
    }

    func testScreens() throws {
        try save("1-home", height: 1500, wait: 4, MainView())
        UserDefaults.standard.set(false, forKey: "surviveCurrentUsesBudgets")
        try save("1b-home-no-budgets", wait: 3, MainView())
        UserDefaults.standard.removeObject(forKey: "surviveCurrentUsesBudgets")
        try save("2-transactions", height: 1300, ExpensesView(showingAdd: .constant(false)))
        try save("3-shared", height: 1200, NavigationStack { SplitExpenseView(expense: dinner) })
        try save("4-parts", height: 1300, ExpenseFormView(expense: shopping))
        try save("4b-also", height: 1300, ExpenseFormView(expense: together))
        try save("5-money-in", height: 1200,
                 IncomingPaymentSheet(payment: try XCTUnwrap(context.fetch(FetchDescriptor<IncomingPayment>()).first { $0.needsCheck })))

        // The rest of the app.
        let groceries = try XCTUnwrap(context.fetch(FetchDescriptor<BudgetCategory>()).first { $0.name == "Groceries" })
        let period = try XCTUnwrap(context.fetch(FetchDescriptor<BudgetPeriod>()).first)
        try save("11-new-payment", ExpenseFormView())
        UserDefaults.standard.set("Groceries", forKey: "lastCategoryName")
        try save("11b-new-payment-filled", ExpenseFormView(amountText: "12.50"))
        // The coffee you pay cash again and again.
        for daysAgo in 1...3 {
            let coffee = Expense(amount: d("2.80"), date: .now.addingTimeInterval(-Double(daysAgo) * 86_400), note: "Coffee", category: nil)
            coffee.paymentMethod = "cash"
            context.insert(coffee)
            coffee.category = groceries
        }
        try save("11c-new-payment-again", ExpenseFormView())
        let rule = CategoryRule(pattern: "supermarket")
        context.insert(rule)
        rule.category = groceries
        rule.isTrusted = true
        let limited = CategoryRule(pattern: "department store")
        context.insert(limited)
        limited.category = groceries
        limited.limit = .over
        limited.limitMoney = 50
        try save("34-rules", NavigationStack { RulesView() })
        try save("34b-rule", RuleEditView(rule: limited))
        let payment = Expense(amount: d("86.10"), date: .now, note: "ENERGY COMPANY N.V. ALGEMEEN DOORLOPEND INCASSANT", category: nil)
        payment.source = "bank"
        payment.accountName = "Current account"
        context.insert(payment)
        payment.category = groceries
        try save("35-bank-payment", height: 1300, ExpenseFormView(expense: payment))
        context.delete(payment)
        try save("12-plan", height: 1300, PlanView())
        try save("13-settings", height: 1400, SettingsView())
        try save("14-category", height: 1200, CategoryEditSheet(category: groceries, period: period))
        try save("15-icons", IconPickerSheet(icon: .constant("cart"), color: .green, name: "Groceries"))
        try save("16-icon-search", IconPickerSheet(icon: .constant("cart"), color: .green, searchText: "vakantie"))
        try save("17-goals", NavigationStack { GoalsView() })
        try save("18-goal", height: 1200, GoalEditView(goal: try context.fetch(FetchDescriptor<SavingsGoal>()).first))
        try save("19-category-detail", height: 1300, NavigationStack { CategoryDetailView(category: groceries, period: period) })
        try save("20-fixed-costs", height: 1200, NavigationStack { PeriodFixedCostsView(period: period) })
        // One not paid yet and one partly paid, so every state is in the picture.
        let rent = try XCTUnwrap(period.sortedFixedCosts.first { $0.name == "Rent" })
        let energy = try XCTUnwrap(period.sortedFixedCosts.first { $0.name == "Energy" })
        rent.markedUnpaid = true
        energy.paidMoney = d("45")
        try save("21-still-to-pay", height: 1100, wait: 4, NavigationStack { StillToPayView(period: period) })
        // Looking ahead.
        let card = PlannedPayment(name: "Credit card", amount: d("210"), date: .now.addingTimeInterval(8 * 86_400))
        card.repeats = .monthly
        card.seriesKey = "card"
        card.repeatDay = Calendar.current.component(.day, from: card.date)
        context.insert(card)
        context.insert(ExpectedIncome(name: "Holiday pay", amount: d("1480"), date: .now.addingTimeInterval(150 * 86_400), repeatsYearly: true))
        let templates = try context.fetch(FetchDescriptor<FixedCostTemplate>())
        if let energyTemplate = templates.first(where: { $0.name == "Energy" }) {
            energyTemplate.loanMoney = 4200
            energyTemplate.loanDate = .now
            energyTemplate.loanRate = d("4.5")
        }
        try save("36-day-by-day", height: 1300, wait: 3, NavigationStack { DayByDayView(period: period) })
        try save("36b-calendar", height: 1300, wait: 3, NavigationStack { DayByDayView(period: period, showsCalendar: true) })
        try save("37-afford", height: 1100, wait: 3, NavigationStack { AffordView(amountText: "400") })
        try save("38-planned-repeat", height: 1100, PlannedPaymentEditView(payment: card, defaultDate: .now))
        try save("38b-income", height: 1100, NavigationStack { PeriodIncomeView(period: period) })
        try save("38c-loan", height: 1300, FixedCostEditView(period: period, target: .edit(energy)))
        rent.markedUnpaid = false
        energy.paidMoney = 0
        try save("21b-set-aside", NavigationStack { SetAsideView(period: period) })
        let bank = try XCTUnwrap(context.fetch(FetchDescriptor<BankConnection>()).first)
        let validUntil = bank.validUntil
        bank.validUntil = .now.addingTimeInterval(3 * 86_400)
        try save("1c-home-bank-ends", wait: 3, MainView())
        bank.validUntil = validUntil
        try save("22-money-now", NavigationStack { MoneyNowView() })
        try save("23-budgets", height: 1000, NavigationStack { PeriodBudgetsView(period: period) })
        try save("24-planned", NavigationStack { PlannedPaymentsView(period: period) })
        try save("25-setup", SetupWizardView())
        try save("26-setup-budgets", SetupWizardView(step: .budgets))
        try save("27-insights", height: 2200, wait: 3, NavigationStack { InsightsView() })
        try save("27b-insights-year", height: 2200, wait: 3, NavigationStack { InsightsView(span: .year) })
        try save("27c-insights-all", height: 1500, wait: 3, NavigationStack { InsightsView(span: .all) })
        try save("28-look-back", height: 1300, NavigationStack { LookBackView(period: period) })
        try save("28b-shops-and-rules", height: 1000, NavigationStack { ShopsAndRulesView() })
        AppFormat.hidesAmounts = true
        try save("1d-home-hidden", height: 1500, wait: 4, MainView())
        AppFormat.hidesAmounts = false
        try save("29-check-in", height: 1100, CheckInView(period: period))
        Toast.shared.show("$12.50 added to Groceries", icon: "cart", color: .green)
        try save("30-home-dark", height: 1500, dark: true, MainView())
        Toast.shared.hide()
        // With the next period planned.
        PeriodManager.planNextPeriod(after: period, context: context)
        UserDefaults.standard.set(true, forKey: "surviveNextIsOpen")
        try save("31-home-next", height: 1700, MainView())
        UserDefaults.standard.removeObject(forKey: "surviveNextIsOpen")
        for item in try context.fetch(FetchDescriptor<Expense>()).prefix(3) {
            item.needsReview = true
        }
        try save("32-to-check", height: 1200, wait: 3, ExpensesView(showingAdd: .constant(false)))
        // Money left the account, and the bank hasn't said what for.
        let current = try XCTUnwrap(bank.accounts?.first)
        for balance in ["100", "96.73"] {
            BalanceGaps.shared.update(accounts: [current], transactions: [
                FetchedTransaction(id: "g1", date: .now, amount: d("5"), isDebit: true, counterparty: "",
                                   accountName: current.displayName),
            ], from: .now.addingTimeInterval(-5 * 86_400), balances: [current.uid: d(balance)],
               home: current.currency.uppercased(), context: context)
        }
        try save("32b-money-out", height: 1200, wait: 3, ExpensesView(showingAdd: .constant(false)))
        try save("32c-money-out-home", height: 1700, wait: 4, MainView())
        let gap = try XCTUnwrap(BalanceGaps.shared.toAsk(expenses: []).first)
        try save("32d-money-out-form", height: 1200, wait: 2, ExpenseFormView(gap: gap))
        BalanceGaps.shared.reset()

        BankReport.shared.update(transactions: [
            FetchedTransaction(id: "r1", date: .now, amount: d("3.27"), isDebit: true, counterparty: "Supermarket",
                               accountName: "Current account", isPending: true),
            FetchedTransaction(id: "r2", date: .now, amount: d("50"), isDebit: true, counterparty: "ATM Station",
                               accountName: "Current account"),
            FetchedTransaction(id: "r3", date: .now, amount: d("145"), isDebit: true, counterparty: "Energy",
                               accountName: "Current account"),
        ], ownIBANs: [], plannedIDs: [], withdrawalIDs: ["r2"], context: context)
        try save("33-bank-report", NavigationStack { BankReportView() })

        // Budgets, trips and subscriptions.
        let allCategories = try context.fetch(FetchDescriptor<BudgetCategory>(sortBy: [SortDescriptor(\.sortOrder)]))
        let everything = try context.fetch(FetchDescriptor<Expense>())
        if let busiest = allCategories.max(by: {
            PeriodManager.spent(in: period, category: $0, expenses: everything) < PeriodManager.spent(in: period, category: $1, expenses: everything)
        }) {
            busiest.subList = ["Supermarket", "Eating out"]
            for (index, item) in everything.filter({ $0.category === busiest && period.contains($0.date) }).enumerated() where index % 3 != 2 {
                item.subName = busiest.subList[index % 2]
            }
            try save("39-category", height: 1500, wait: 4, NavigationStack { CategoryDetailView(category: busiest, period: period) })
            try save("39b-move-budget", height: 1000, MoveBudgetView(category: busiest, period: period, amount: 35))
            try save("39c-category-edit", height: 1500, CategoryEditSheet(category: busiest, period: period))
        }
        let trip = TripBudget(name: "City trip", icon: "airplane", colorName: "teal", amount: 600,
                              startDate: .now.addingTimeInterval(-3 * 86_400), endDate: .now.addingTimeInterval(4 * 86_400))
        context.insert(trip)
        try save("40-trip", height: 1200, wait: 4, NavigationStack { TripDetailView(trip: trip) })
        try save("40b-trip-edit", height: 1200, TripEditView(trip: trip))
        try save("40c-home-trip", height: 2300, wait: 4, MainView())
        for template in templates.prefix(2) { template.isSubscription = true }
        templates.first?.cancelBy = .now.addingTimeInterval(20 * 86_400)
        try save("41-subscriptions", height: 1100, NavigationStack { SubscriptionsView() })
        try save("41b-price-history", NavigationStack {
            PriceHistoryView(name: "Streaming", points: [
                .init(date: .now.addingTimeInterval(-500 * 86_400), amount: d("9.99")),
                .init(date: .now.addingTimeInterval(-260 * 86_400), amount: d("11.99")),
                .init(date: .now.addingTimeInterval(-40 * 86_400), amount: d("13.99")),
            ])
        })
        if let goal = try context.fetch(FetchDescriptor<SavingsGoal>()).first {
            try save("42-goal", height: 1400, GoalEditView(goal: goal))
        }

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
