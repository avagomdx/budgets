import Foundation
import SwiftData
import UIKit
import BackgroundTasks
import CryptoKit

// MARK: - Home Assistant

/// Sends a summary of your budget to Home Assistant, so it can be shown on a dashboard
/// (for example a Tessera touch screen).
///
/// The iPhone can't be asked for data (iOS freezes the app in the background), so Budget sends it:
/// a POST to a Home Assistant webhook after every change, when you open or leave the app, and
/// now and then in the background. Only totals per period, budget and savings goal are sent:
/// no transactions, payees or bank details.
@MainActor
enum HomeAssistant {
    nonisolated static let enabledKey = "homeAssistantEnabled"
    nonisolated static let localURLKey = "homeAssistantLocalURL"
    nonisolated static let remoteURLKey = "homeAssistantRemoteURL"
    nonisolated static let lastSentKey = "homeAssistantLastSent"
    nonisolated static let lastErrorKey = "homeAssistantLastError"
    private static let lastHashKey = "homeAssistantLastPayloadHash"
    private static let webhookAccount = "home-assistant-webhook-id"
    nonisolated static let refreshTaskID = "com.anthony.budget.home-assistant-refresh"

    /// How long an unchanged summary isn't sent again.
    private static let resendAfter: TimeInterval = 15 * 60

    static var isEnabled: Bool { UserDefaults.standard.bool(forKey: enabledKey) }

    static var webhookID: String {
        get {
            Keychain.load(account: webhookAccount).flatMap { String(data: $0, encoding: .utf8) } ?? ""
        }
        set {
            let value = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if value.isEmpty {
                Keychain.delete(account: webhookAccount)
            } else {
                try? Keychain.save(Data(value.utf8), account: webhookAccount)
            }
        }
    }

    /// A new, hard to guess webhook ID (Home Assistant webhooks have no password: the ID is the secret).
    static func makeWebhookID() -> String {
        let bytes = (0..<16).map { _ in UInt8.random(in: 0...255) }
        return "budget_" + bytes.map { String(format: "%02x", $0) }.joined()
    }

    /// Home Assistant's own address on most home networks.
    nonisolated static let defaultLocalURL = "http://homeassistant.local:8123"

    static var localURL: String { UserDefaults.standard.string(forKey: localURLKey) ?? defaultLocalURL }
    static var remoteURL: String { UserDefaults.standard.string(forKey: remoteURLKey) ?? "" }

    static var lastSent: Date? {
        let value = UserDefaults.standard.double(forKey: lastSentKey)
        return value > 0 ? Date(timeIntervalSince1970: value) : nil
    }

    static var isConfigured: Bool {
        isEnabled && !webhookID.isEmpty && !webhookURLs(id: "x").isEmpty
    }

    /// The webhook on the local address first, then on the remote one.
    static func webhookURLs(id: String) -> [URL] {
        [localURL, remoteURL].compactMap { webhookURL(base: $0, id: id) }
    }

    /// `http://homeassistant.local:8123` + ID → `http://homeassistant.local:8123/api/webhook/<ID>`.
    nonisolated static func webhookURL(base: String, id: String) -> URL? {
        var text = base.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !id.isEmpty else { return nil }
        if !text.contains("://") {
            text = "http://" + text
        }
        while text.hasSuffix("/") {
            text.removeLast()
        }
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https", url.host?.isEmpty == false,
              let encoded = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else { return nil }
        return URL(string: text + "/api/webhook/" + encoded)
    }

    // MARK: Sending

    private static var pending: Task<Void, Never>?
    private static var isSending = false

    /// Call after any change: sends the summary a moment later (several changes in a row are sent once).
    static func dataChanged() {
        guard isConfigured else { return }
        pending?.cancel()
        pending = Task {
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            await send()
        }
    }

    /// Sends the summary now. Skipped when nothing changed since the last time (unless `force`).
    /// Returns nil when it was sent (or didn't need to be), otherwise what went wrong.
    @discardableResult
    static func send(force: Bool = false) async -> String? {
        guard isEnabled || force else { return nil }
        let id = webhookID
        let urls = webhookURLs(id: id)
        guard !id.isEmpty, !urls.isEmpty else { return "Fill in the address of Home Assistant and a webhook ID." }
        if let storeError = StoreSafety.openError { return storeError }
        if isSending && !force {
            // Try again once the summary on its way has been sent.
            dataChanged()
            return nil
        }
        isSending = true
        defer { isSending = false }

        let snapshot = HomeAssistantSnapshot.make(context: BudgetApp.container.mainContext)
        let hash = snapshot.contentHash
        let defaults = UserDefaults.standard
        if !force, defaults.string(forKey: lastHashKey) == hash,
           let lastSent, Date.now.timeIntervalSince(lastSent) < resendAfter {
            return nil
        }
        guard let body = try? snapshot.json() else { return "The summary couldn't be made." }

        // Leaving the app gives only a few seconds; ask iOS for a little more to finish sending.
        let background = UIApplication.shared.beginBackgroundTask(withName: "Home Assistant")
        defer {
            if background != .invalid {
                UIApplication.shared.endBackgroundTask(background)
            }
        }

        var problems: [String] = []
        for url in urls {
            if Task.isCancelled { return "Cancelled." }
            // The local address doesn't answer away from home: don't wait long for it.
            let isLocal = url == webhookURL(base: localURL, id: id)
            if let problem = await post(body, to: url, timeout: isLocal ? 6 : 15) {
                problems.append(problem)
                continue
            }
            defaults.set(Date.now.timeIntervalSince1970, forKey: lastSentKey)
            defaults.set(hash, forKey: lastHashKey)
            defaults.removeObject(forKey: lastErrorKey)
            return nil
        }
        let message = problems.joined(separator: "\n")
        defaults.set(message, forKey: lastErrorKey)
        return message
    }

    private static func post(_ body: Data, to url: URL, timeout: TimeInterval) async -> String? {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        request.timeoutInterval = timeout
        let host = url.host ?? url.absoluteString
        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(status) else { return "\(host): Home Assistant answered \(status)." }
            return nil
        } catch {
            return "\(host): \(error.localizedDescription)"
        }
    }

    // MARK: Background refresh

    /// Must be called before the app has finished launching.
    nonisolated static func registerBackgroundRefresh() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: refreshTaskID, using: nil) { task in
            guard let task = task as? BGAppRefreshTask else {
                task.setTaskCompleted(success: false)
                return
            }
            Task { @MainActor in
                handle(task)
            }
        }
    }

    /// Asks iOS to wake Budget in about half an hour (iOS decides when, based on how you use the app).
    static func scheduleBackgroundRefresh() {
        guard isConfigured else {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: refreshTaskID)
            return
        }
        let request = BGAppRefreshTaskRequest(identifier: refreshTaskID)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 30 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }

    private static func handle(_ task: BGAppRefreshTask) {
        scheduleBackgroundRefresh()
        let work = Task { @MainActor in
            if StoreSafety.openError == nil {
                // After payday the new period has to exist before its numbers can be sent.
                PeriodManager.ensureCurrentPeriod(context: BudgetApp.container.mainContext)
            }
            let problem = await send()
            task.setTaskCompleted(success: problem == nil)
        }
        task.expirationHandler = {
            work.cancel()
        }
    }

    // MARK: Configuration for Home Assistant

    /// YAML for Home Assistant's configuration.yaml: one sensor per number, and Tessera cards.
    static func configurationYAML() -> String {
        HomeAssistantSnapshot.configurationYAML(
            webhookID: webhookID.isEmpty ? "<webhook ID>" : webhookID,
            localOnly: remoteURL.trimmingCharacters(in: .whitespaces).isEmpty,
            currency: AppFormat.currencyCode
        )
    }
}

// MARK: - What is sent

/// The summary sent to Home Assistant, as JSON with snake_case keys.
struct HomeAssistantSnapshot: Encodable, Equatable {
    struct Category: Encodable, Equatable {
        var name: String
        var icon: String
        var budget: Double
        var spent: Double
        var left: Double
        var percent: Int
    }

    struct Goal: Encodable, Equatable {
        var name: String
        var icon: String
        var target: Double
        var saved: Double
        var percent: Int
        var deadline: String?
    }

    struct Tessera: Encodable, Equatable {
        var overview: [String]
        var budgets: [String]
        var goals: [String]
    }

    /// False until there's a current period (before the setup, for example).
    var hasPeriod: Bool
    var currency: String
    var period: String
    var periodStart: String
    var periodEnd: String
    var nextPayday: String
    var daysLeft: Int
    var daysTotal: Int
    var income: Double
    var fixedCosts: Double
    var planned: Double
    var carriedOver: Double
    var spent: Double
    var leftToSpend: Double
    var perDay: Double
    /// Left at payday if you keep spending like this; nil early in the period.
    var forecastLeft: Double?
    var budgetsTotal: Double
    var budgetsLeft: Double
    var toCheck: Int
    var bankBalance: Double?
    var cash: Double?
    var moneyNow: Double?
    var categories: [Category]
    var goals: [Goal]
    var tessera: Tessera
    /// When this summary was made (not part of `contentHash`).
    var updated: String

    func json() throws -> Data {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(self)
    }

    /// Same for the same numbers, so an unchanged summary isn't sent again.
    var contentHash: String {
        var copy = self
        copy.updated = ""
        let data = (try? copy.json()) ?? Data()
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func day(_ date: Date) -> String {
        date.formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day())
    }

    @MainActor
    static func make(context: ModelContext, now: Date = .now) -> HomeAssistantSnapshot {
        let periods = (try? context.fetch(FetchDescriptor<BudgetPeriod>(sortBy: [SortDescriptor(\.startDate)]))) ?? []
        let expenses = (try? context.fetch(FetchDescriptor<Expense>())) ?? []
        let categories = (try? context.fetch(FetchDescriptor<BudgetCategory>(sortBy: [SortDescriptor(\.sortOrder)]))) ?? []
        let goals = (try? context.fetch(FetchDescriptor<SavingsGoal>(sortBy: [SortDescriptor(\.createdAt)]))) ?? []
        let connections = (try? context.fetch(FetchDescriptor<BankConnection>())) ?? []
        let withdrawals = (try? context.fetch(FetchDescriptor<CashWithdrawal>())) ?? []
        let toCheck = (try? context.fetchCount(FetchDescriptor<Expense>(
            predicate: #Predicate<Expense> { $0.needsReview == true }))) ?? 0
        let currency = AppFormat.currencySymbol
        let updated = now.formatted(Date.ISO8601FormatStyle(timeZone: .current))

        var bank: Double?
        var cash: Double?
        var moneyNow: Double?
        if Money.isKnown(connections: connections) {
            let bankTotal = Money.bankTotal(connections: connections)
            let cashTotal = CashWallet.balance(expenses: expenses, withdrawals: withdrawals)
            bank = bankTotal?.double
            cash = CashWallet.countedAt == nil ? nil : cashTotal.double
            moneyNow = ((bankTotal ?? 0) + (CashWallet.countedAt == nil ? 0 : cashTotal)).double
        }

        let goalItems: [Goal] = goals.map { goal in
            let saved = GoalMath.progress(of: goal, periods: periods)
            return Goal(name: goal.name, icon: TesseraCard.icon(for: goal.icon), target: goal.target.double,
                        saved: saved.double, percent: percent(saved, of: goal.target),
                        deadline: goal.deadline.map(day))
        }

        guard let current = periods.last(where: { $0.contains(now) }) else {
            return HomeAssistantSnapshot(
                hasPeriod: false, currency: AppFormat.currencyCode, period: "", periodStart: "", periodEnd: "",
                nextPayday: "", daysLeft: 0, daysTotal: 0, income: 0, fixedCosts: 0, planned: 0, carriedOver: 0,
                spent: 0, leftToSpend: 0, perDay: 0, forecastLeft: nil, budgetsTotal: 0, budgetsLeft: 0,
                toCheck: toCheck, bankBalance: bank, cash: cash, moneyNow: moneyNow, categories: [],
                goals: goalItems,
                tessera: Tessera(overview: [], budgets: [], goals: TesseraCard.goals(goalItems, currency: currency)),
                updated: updated)
        }

        let calendar = Calendar.current
        let spent = PeriodManager.spent(in: current, expenses: expenses)
        let carried = PeriodManager.carriedOver(into: current, expenses: expenses)
        let left = carried + current.availableToSpend - spent
        let daysLeft = max(calendar.dateComponents([.day], from: calendar.startOfDay(for: now),
                                                   to: current.endDate).day ?? 0, 1)
        let daysTotal = max(calendar.dateComponents([.day], from: current.startDate, to: current.endDate).day ?? 0, 1)
        let perDay = left > 0 ? (left / Decimal(daysLeft)).roundedToCents : 0
        let forecast = Insights.forecast(period: current, spent: spent, carried: carried)

        var categoryItems: [Category] = []
        for category in categories {
            let budget = current.budget(for: category)
            guard budget > 0 else { continue }
            let categorySpent = PeriodManager.spent(in: current, category: category, expenses: expenses)
            categoryItems.append(Category(name: category.name, icon: TesseraCard.icon(for: category.icon),
                                          budget: budget.double, spent: categorySpent.double,
                                          left: (budget - categorySpent).double,
                                          percent: percent(categorySpent, of: budget)))
        }
        let budgetsTotal = categoryItems.reduce(0) { $0 + $1.budget }
        let budgetsLeft = categoryItems.reduce(0) { $0 + max(0, $1.left) }

        let numbers = TesseraCard.Overview(left: left.double, perDay: perDay.double, daysLeft: daysLeft,
                                           daysTotal: daysTotal, spent: spent.double, toCheck: toCheck,
                                           forecastLeft: forecast?.left.double, moneyNow: moneyNow)
        return HomeAssistantSnapshot(
            hasPeriod: true,
            currency: AppFormat.currencyCode,
            period: AppFormat.periodTitle(start: current.startDate, lastDay: current.lastDay),
            periodStart: day(current.startDate),
            periodEnd: day(current.lastDay),
            nextPayday: day(current.endDate),
            daysLeft: daysLeft,
            daysTotal: daysTotal,
            income: current.totalIncome.double,
            fixedCosts: current.totalFixedCosts.double,
            planned: current.totalPlanned.double,
            carriedOver: carried.double,
            spent: spent.double,
            leftToSpend: left.double,
            perDay: perDay.double,
            forecastLeft: forecast?.left.double,
            budgetsTotal: budgetsTotal,
            budgetsLeft: budgetsLeft,
            toCheck: toCheck,
            bankBalance: bank,
            cash: cash,
            moneyNow: moneyNow,
            categories: categoryItems,
            goals: goalItems,
            tessera: Tessera(overview: TesseraCard.overview(numbers, currency: currency),
                             budgets: TesseraCard.budgets(categoryItems, currency: currency),
                             goals: TesseraCard.goals(goalItems, currency: currency)),
            updated: updated)
    }

    private static func percent(_ part: Decimal, of total: Decimal) -> Int {
        guard total > 0 else { return 0 }
        return Int((part.fraction(of: total) * 100).rounded())
    }
}

// MARK: - Tessera cards

/// Parts for Tessera's "Custom card" tile: one text per part, fields split by `|`
/// (kind, value, unit, label, colour, icon, lowest, highest). At most 8 parts of at most 48 bytes.
enum TesseraCard {
    static let maxParts = 8
    static let maxBytes = 48

    /// One part, cut to fit: first the label gets shorter, then the icon is left out.
    static func part(_ kind: String, value: String, unit: String = "", label: String = "",
                     colour: String = "", icon: String = "", range: (Int, Int)? = nil) -> String {
        func clean(_ text: String) -> String {
            text.replacingOccurrences(of: "|", with: "/").replacingOccurrences(of: "\n", with: " ")
        }
        func join(_ label: String, _ icon: String) -> String {
            var fields = [kind, clean(value), clean(unit), label, colour, icon]
            if let range {
                fields += [String(range.0), String(range.1)]
            }
            while fields.count > 1, fields.last?.isEmpty == true {
                fields.removeLast()
            }
            return fields.joined(separator: "|")
        }
        /// The label cut until the part fits, and how many characters of it are left.
        func fitted(icon: String) -> (text: String, kept: Int) {
            var name = clean(label)
            var result = join(name, icon)
            while result.utf8.count > maxBytes, !name.isEmpty {
                name.removeLast()
                let short = name.trimmingCharacters(in: .whitespaces)
                result = join(short.isEmpty ? "" : short + "…", icon)
            }
            return (result, name.count)
        }
        let withIcon = fitted(icon: icon)
        // A readable name matters more than the icon.
        if icon.isEmpty || withIcon.kept >= min(10, clean(label).count) {
            return withIcon.text
        }
        return fitted(icon: "").text
    }

    /// A whole amount for the small screen: 1234.56 → "1235".
    static func amount(_ value: Double) -> String {
        guard value.isFinite else { return "0" }
        return String(Int(value.rounded()))
    }

    /// Green when fine, orange near the limit, red over it.
    static func colour(used percent: Int) -> String {
        percent > 100 ? "red" : (percent >= 80 ? "orange" : "green")
    }

    struct Overview {
        var left: Double
        var perDay: Double
        var daysLeft: Int
        var daysTotal: Int
        var spent: Double
        var toCheck: Int
        var forecastLeft: Double?
        var moneyNow: Double?
    }

    static func overview(_ numbers: Overview, currency: String) -> [String] {
        var parts = [
            part("value", value: amount(numbers.left), unit: currency, label: "Left to spend",
                 colour: numbers.left >= 0 ? "green" : "red", icon: "wallet"),
            part("value", value: amount(numbers.perDay), unit: currency, label: "Per day",
                 colour: "blue", icon: "calendar-today"),
            part("ring", value: String(numbers.daysLeft), unit: numbers.daysLeft == 1 ? "day" : "days",
                 label: "To payday", colour: "blue", icon: "calendar-clock", range: (0, numbers.daysTotal)),
            part("value", value: amount(numbers.spent), unit: currency, label: "Spent",
                 colour: "gray", icon: "cart"),
        ]
        if let forecast = numbers.forecastLeft {
            parts.append(part("value", value: amount(forecast), unit: currency, label: "At payday",
                              colour: forecast >= 0 ? "green" : "orange", icon: "chart-line"))
        }
        if let money = numbers.moneyNow {
            parts.append(part("value", value: amount(money), unit: currency, label: "Money now",
                              colour: "blue", icon: "bank"))
        }
        parts.append(part("value", value: String(numbers.toCheck), label: "To check",
                          colour: numbers.toCheck > 0 ? "orange" : "green",
                          icon: numbers.toCheck > 0 ? "alert-circle-outline" : "check-circle-outline"))
        return Array(parts.prefix(maxParts))
    }

    /// A bar per budget: spent, from 0 to the budget. The largest budgets when there are more than 8.
    static func budgets(_ categories: [HomeAssistantSnapshot.Category], currency: String) -> [String] {
        let shown = categories.count > maxParts
            ? Set(categories.sorted { $0.budget > $1.budget }.prefix(maxParts).map(\.name))
            : Set(categories.map(\.name))
        return categories.filter { shown.contains($0.name) }.prefix(maxParts).map { category in
            part("bar", value: amount(category.spent), unit: currency, label: category.name,
                 colour: colour(used: category.percent), icon: category.icon,
                 range: (0, max(Int(category.budget.rounded()), 1)))
        }
    }

    /// A ring per savings goal: how far along it is.
    static func goals(_ goals: [HomeAssistantSnapshot.Goal], currency: String) -> [String] {
        goals.prefix(maxParts).map { goal in
            part("ring", value: String(min(goal.percent, 100)), unit: "%", label: goal.name,
                 colour: goal.percent >= 100 ? "green" : "mint", icon: goal.icon, range: (0, 100))
        }
    }

    /// Material Design Icons name (as Home Assistant uses) for the app's SF Symbols.
    static func icon(for symbol: String) -> String {
        icons[symbol] ?? "tag"
    }

    private static let icons: [String: String] = [
        // Food & drink
        "cart": "cart", "basket": "basket", "fork.knife": "silverware-fork-knife", "cup.and.saucer": "coffee",
        "mug": "coffee", "wineglass": "glass-wine", "takeoutbag.and.cup.and.straw": "food-takeout-box",
        "birthday.cake": "cake-variant", "carrot": "carrot", "fish": "fish", "popcorn": "popcorn",
        "frying.pan": "pot-steam",
        // Home
        "house": "home", "sofa": "sofa", "bed.double": "bed", "lamp.floor": "floor-lamp", "lightbulb": "lightbulb",
        "bolt": "flash", "drop": "water", "flame": "fire", "washer": "washing-machine",
        "wrench.and.screwdriver": "tools", "hammer": "hammer", "paintbrush": "brush", "leaf": "leaf",
        "tree": "tree", "spigot": "water-pump", "key": "key",
        // Transport
        "car": "car", "fuelpump": "gas-station", "bolt.car": "car-electric", "bus": "bus", "tram": "tram",
        "bicycle": "bicycle", "scooter": "scooter", "airplane": "airplane", "sailboat": "sail-boat",
        "ferry": "ferry", "parkingsign.circle": "parking", "road.lanes": "road",
        // Shopping
        "bag": "shopping", "tshirt": "tshirt-crew", "shoe": "shoe-sneaker", "eyeglasses": "glasses",
        "gift": "gift", "shippingbox": "package-variant", "storefront": "storefront", "tag": "tag",
        "giftcard": "wallet-giftcard", "handbag": "purse", "comb": "hair-dryer", "scissors": "content-cut",
        // Health & care
        "heart": "heart", "cross.case": "medical-bag", "pills": "pill", "stethoscope": "stethoscope",
        "bandage": "bandage", "facemask": "face-mask", "figure.run": "run", "dumbbell": "dumbbell",
        "figure.yoga": "yoga", "brain.head.profile": "brain", "tooth": "tooth", "hand.raised": "hand-back-right",
        // Fun & hobby
        "gamecontroller": "gamepad-variant", "film": "movie", "tv": "television", "music.note": "music-note",
        "headphones": "headphones", "book": "book-open-variant", "camera": "camera", "paintpalette": "palette",
        "guitars": "guitar-acoustic", "puzzlepiece": "puzzle", "theatermasks": "drama-masks",
        "ticket": "ticket", "party.popper": "party-popper", "soccerball": "soccer", "tennisball": "tennis-ball",
        "figure.hiking": "hiking", "tent": "tent", "beach.umbrella": "beach",
        // Family & pets
        "person": "account", "person.2": "account-multiple", "figure.2.and.child.holdinghands": "human-male-female-child",
        "stroller": "baby-carriage", "teddybear": "teddy-bear", "graduationcap": "school", "backpack": "bag-personal",
        "pawprint": "paw", "dog": "dog", "cat": "cat", "bird": "bird", "heart.circle": "heart-circle",
        // Money & work
        "creditcard": "credit-card", "banknote": "cash", "eurosign.circle": "currency-eur",
        "building.columns": "bank", "chart.line.uptrend.xyaxis": "chart-line", "percent": "percent",
        "doc.text": "file-document", "briefcase": "briefcase", "laptopcomputer": "laptop", "iphone": "cellphone",
        "phone": "cellphone", "wifi": "wifi", "envelope": "email", "shield": "shield", "umbrella": "umbrella",
        "repeat": "repeat",
        // Other
        "star": "star", "sparkles": "creation", "sun.max": "white-balance-sunny", "moon": "weather-night",
        "globe": "earth", "map": "map", "suitcase": "bag-suitcase", "calendar": "calendar", "clock": "clock",
        "crown": "crown", "flag": "flag", "ellipsis.circle": "dots-horizontal-circle",
    ]
}

// MARK: - YAML for Home Assistant

extension HomeAssistantSnapshot {
    /// Trigger-based template sensors fed by the webhook. Home Assistant keeps their last state
    /// over a restart, so the screen shows the latest numbers until the iPhone sends new ones.
    static func configurationYAML(webhookID: String, localOnly: Bool, currency: String) -> String {
        func money(_ id: String, _ name: String, _ key: String, _ icon: String) -> String {
            """
                  - name: \(name)
                    unique_id: \(id)
                    icon: mdi:\(icon)
                    unit_of_measurement: \(currency)
                    device_class: monetary
                    state: "{{ trigger.json.\(key) | float(0) }}"

            """
        }
        func card(_ id: String, _ name: String, _ key: String, _ icon: String) -> String {
            """
                  - name: \(name)
                    unique_id: \(id)
                    icon: mdi:\(icon)
                    state: "{{ trigger.json.updated }}"
                    attributes:
                      elements: "{{ trigger.json.tessera.\(key) }}"

            """
        }
        var yaml = """
        # Budget → Home Assistant
        # Paste into configuration.yaml (merge with an existing "template:" section if there is one),
        # then Developer tools → YAML → Template entities, or restart Home Assistant.
        # The sensors appear after Budget has sent its numbers once (Settings → Home Assistant → Send now).
        template:
          - trigger:
              - trigger: webhook
                webhook_id: \(webhookID)
                allowed_methods: [POST]
                local_only: \(localOnly ? "true" : "false")
            sensor:

        """
        yaml += """
              - name: Budget left to spend
                unique_id: budget_left_to_spend
                icon: mdi:wallet
                unit_of_measurement: \(currency)
                device_class: monetary
                state: "{{ trigger.json.left_to_spend | float(0) }}"
                attributes:
                  period: "{{ trigger.json.period }}"
                  next_payday: "{{ trigger.json.next_payday }}"
                  income: "{{ trigger.json.income }}"
                  fixed_costs: "{{ trigger.json.fixed_costs }}"
                  planned: "{{ trigger.json.planned }}"
                  carried_over: "{{ trigger.json.carried_over }}"
                  budgets_total: "{{ trigger.json.budgets_total }}"
                  budgets_left: "{{ trigger.json.budgets_left }}"
                  categories: "{{ trigger.json.categories }}"
                  goals: "{{ trigger.json.goals }}"
                  updated: "{{ trigger.json.updated }}"

        """
        yaml += money("budget_per_day", "Budget per day", "per_day", "calendar-today")
        yaml += money("budget_spent", "Budget spent", "spent", "cart")
        yaml += money("budget_forecast_left", "Budget left at payday", "forecast_left", "chart-line")
        yaml += money("budget_money_now", "Budget money now", "money_now", "bank")
        yaml += """
              - name: Budget days to payday
                unique_id: budget_days_left
                icon: mdi:calendar-clock
                unit_of_measurement: d
                state: "{{ trigger.json.days_left | int(0) }}"
              - name: Budget to check
                unique_id: budget_to_check
                icon: mdi:alert-circle-outline
                state: "{{ trigger.json.to_check | int(0) }}"

        """
        yaml += card("budget_card_overview", "Budget card overview", "overview", "view-dashboard")
        yaml += card("budget_card_budgets", "Budget card budgets", "budgets", "chart-bar")
        yaml += card("budget_card_goals", "Budget card goals", "goals", "piggy-bank")
        return yaml
    }
}
