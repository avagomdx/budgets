import Foundation
import SwiftData
import UIKit
import BackgroundTasks
import CryptoKit

// MARK: - Home Assistant

/// Sends a summary of your budget to Home Assistant, so it can be shown on a dashboard
/// (for example a Tessera touch screen).
///
/// Budget connects the way Home Assistant's own phone app does (the Mobile App integration):
/// with a long-lived access token it registers itself once as a device called "Budget",
/// and from then on it sends its sensors to that device's webhook. The token is only used
/// to connect and isn't kept.
///
/// The iPhone can't be asked for data (iOS freezes the app in the background), so Budget sends it:
/// after every change, when you open or leave the app, and now and then in the background.
/// Only totals per period, budget and savings goal are sent: no transactions, payees or bank details.
@MainActor
enum HomeAssistant {
    nonisolated static let enabledKey = "homeAssistantEnabled"
    nonisolated static let localURLKey = "homeAssistantLocalURL"
    nonisolated static let remoteURLKey = "homeAssistantRemoteURL"
    nonisolated static let lastSentKey = "homeAssistantLastSent"
    nonisolated static let lastErrorKey = "homeAssistantLastError"
    /// Changes (with a date) when Budget connects or disconnects, so screens can update.
    nonisolated static let connectionChangedKey = "homeAssistantConnectionChanged"
    private static let lastHashKey = "homeAssistantLastPayloadHash"
    private static let deviceIDKey = "homeAssistantDeviceID"
    private static let sensorsVersionKey = "homeAssistantSensorsVersion"
    private static let registrationAccount = "home-assistant-registration"
    nonisolated static let refreshTaskID = "com.anthony.budget.home-assistant-refresh"

    /// The choice on Home: "Use my budgets" (true) or "Spend nothing more" for this period.
    nonisolated static let homeUsesBudgetsKey = "surviveCurrentUsesBudgets"
    /// Overview card: bank and cash as two values (default) or one "Money now".
    nonisolated static let splitMoneyKey = "homeAssistantSplitMoney"
    /// Budgets card: names of the categories you don't want on it, one per line.
    nonisolated static let hiddenCategoriesKey = "homeAssistantHiddenCategories"

    /// Send this period's transactions (shop names and amounts) too. Off unless you turn it on.
    nonisolated static let sendTransactionsKey = "homeAssistantSendTransactions"

    static var sendTransactions: Bool { UserDefaults.standard.bool(forKey: sendTransactionsKey) }

    static var splitMoney: Bool { UserDefaults.standard.object(forKey: splitMoneyKey) as? Bool ?? true }

    static var hiddenCategories: Set<String> {
        Set((UserDefaults.standard.string(forKey: hiddenCategoriesKey) ?? "")
            .split(separator: "\n").map(String.init))
    }

    /// Home Assistant's own address on most home networks.
    nonisolated static let defaultLocalURL = "http://homeassistant.local:8123"
    /// Name of the device in Home Assistant; sensors are called "Budget Left to spend" and so on.
    static let deviceName = "Budget"

    /// How long an unchanged summary isn't sent again.
    private static let resendAfter: TimeInterval = 15 * 60

    static var isEnabled: Bool { UserDefaults.standard.bool(forKey: enabledKey) }

    static var localURL: String { UserDefaults.standard.string(forKey: localURLKey) ?? defaultLocalURL }
    static var remoteURL: String { UserDefaults.standard.string(forKey: remoteURLKey) ?? "" }

    static var lastSent: Date? {
        let value = UserDefaults.standard.double(forKey: lastSentKey)
        return value > 0 ? Date(timeIntervalSince1970: value) : nil
    }

    // MARK: Registration

    /// What Home Assistant gave Budget when it connected. The webhook ID works like a password.
    struct Registration: Codable, Equatable {
        var webhookID: String
        var cloudhookURL: String?
        var remoteUIURL: String?
    }

    static var registration: Registration? {
        get {
            Keychain.load(account: registrationAccount).flatMap { try? JSONDecoder().decode(Registration.self, from: $0) }
        }
        set {
            if let newValue, let data = try? JSONEncoder().encode(newValue) {
                try? Keychain.save(data, account: registrationAccount)
            } else {
                Keychain.delete(account: registrationAccount)
            }
            UserDefaults.standard.removeObject(forKey: sensorsVersionKey)
            UserDefaults.standard.removeObject(forKey: lastHashKey)
            UserDefaults.standard.set(Date.now.timeIntervalSince1970, forKey: connectionChangedKey)
        }
    }

    static var isConnected: Bool { registration != nil }

    static var isConfigured: Bool { isEnabled && isConnected }

    /// The same for every connection from this iPhone, so connecting again replaces the old device.
    private static var deviceID: String {
        if let id = UserDefaults.standard.string(forKey: deviceIDKey) { return id }
        let id = UUID().uuidString
        UserDefaults.standard.set(id, forKey: deviceIDKey)
        return id
    }

    /// `http://homeassistant.local:8123` + path → `http://homeassistant.local:8123/<path>`.
    nonisolated static func url(base: String, path: String) -> URL? {
        var text = base.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if !text.contains("://") {
            text = "http://" + text
        }
        while text.hasSuffix("/") {
            text.removeLast()
        }
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https", url.host?.isEmpty == false else { return nil }
        return URL(string: text + path)
    }

    /// The addresses filled in: at home first, then away from home.
    static var bases: [String] {
        [localURL, remoteURL].filter { url(base: $0, path: "") != nil }
    }

    /// Registers Budget in Home Assistant with a long-lived access token.
    /// Returns nil when connected, otherwise what went wrong. The token isn't stored.
    static func connect(token: String) async -> String? {
        let token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { return L("Paste a long-lived access token first.") }
        return await register(token: token, bases: bases)
    }

    /// Adds Budget as a device (Mobile App integration), then sends the numbers for the first time.
    private static func register(token: String, bases: [String]) async -> String? {
        let urls = bases.compactMap { url(base: $0, path: "/api/mobile_app/registrations") }
        guard !urls.isEmpty else { return L("Fill in the address of Home Assistant.") }

        let info = Bundle.main.infoDictionary
        let body: [String: Any] = [
            "device_id": deviceID,
            "app_id": "com.anthony.budget",
            "app_name": "Budget",
            "app_version": info?["CFBundleShortVersionString"] as? String ?? "1",
            "device_name": deviceName,
            "manufacturer": "Apple",
            "model": UIDevice.current.model,
            "os_name": "iOS",
            "os_version": UIDevice.current.systemVersion,
            "supports_encryption": false,
            "app_data": [String: Any](),
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: body) else { return L("Couldn't connect.") }

        var problems: [String] = []
        for (index, url) in urls.enumerated() {
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
            request.httpBody = data
            request.timeoutInterval = index == 0 ? 8 : 15
            let host = url.host ?? url.absoluteString
            do {
                let (answer, response) = try await URLSession.shared.data(for: request)
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                switch status {
                case 200, 201:
                    guard let json = try? JSONSerialization.jsonObject(with: answer) as? [String: Any],
                          let webhookID = json["webhook_id"] as? String, !webhookID.isEmpty else {
                        return L("\(host): Home Assistant gave an answer Budget doesn't understand.")
                    }
                    registration = Registration(webhookID: webhookID,
                                                cloudhookURL: json["cloudhook_url"] as? String,
                                                remoteUIURL: json["remote_ui_url"] as? String)
                    UserDefaults.standard.set(true, forKey: enabledKey)
                    UserDefaults.standard.removeObject(forKey: lastErrorKey)
                    scheduleBackgroundRefresh()
                    return await send(force: true)
                case 401, 403:
                    return L("Home Assistant didn't accept the token. Make a new long-lived access token and paste all of it.")
                case 404:
                    return L("\(host): the Mobile App integration isn't on. It's part of default_config in configuration.yaml.")
                default:
                    problems.append("\(host): Home Assistant answered \(status).")
                }
            } catch {
                problems.append("\(host): \(error.localizedDescription)")
            }
        }
        return problems.joined(separator: "\n")
    }

    // MARK: Logging in

    /// Budget's identity for Home Assistant's login (IndieAuth). The page that sends the answer back
    /// to the app is on the same host, so Home Assistant accepts it without looking anything up.
    nonisolated static let clientID = "https://avagomdx.github.io/budgets/"
    nonisolated static let redirectURI = "https://avagomdx.github.io/budgets/ha-callback.html"
    nonisolated static let callbackScheme = "budgetapp"

    /// One login attempt: where to log in, and what's needed to check and finish it.
    struct Login {
        let url: URL
        let base: String
        let state: String
        let verifier: String
    }

    /// The first address that answers like Home Assistant (at home first). Also makes iOS ask for
    /// access to the local network before the login screen opens.
    static func reachableBase() async -> String? {
        for (index, base) in bases.enumerated() {
            guard let probe = url(base: base, path: "/api/") else { continue }
            var request = URLRequest(url: probe)
            request.timeoutInterval = index == 0 ? 6 : 12
            // 401 is the normal answer without a token: Home Assistant is there.
            if let (_, response) = try? await URLSession.shared.data(for: request),
               let status = (response as? HTTPURLResponse)?.statusCode, status == 401 || status == 200 {
                return base
            }
        }
        return nil
    }

    /// Home Assistant's own login page, with PKCE so the code is useless to anyone else.
    nonisolated static func login(base: String) -> Login? {
        let state = randomString()
        let verifier = randomString() + randomString()
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64URLEncoded
        guard let authorize = url(base: base, path: "/auth/authorize"),
              var components = URLComponents(url: authorize, resolvingAgainstBaseURL: false) else { return nil }
        components.queryItems = [
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
        ]
        guard let url = components.url else { return nil }
        return Login(url: url, base: base, state: state, verifier: verifier)
    }

    /// After logging in: trades the code for a token, adds Budget as a device, and throws the token away.
    static func finishLogin(_ callback: URL, _ login: Login) async -> String? {
        let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        if let error = value("error") {
            return error == "access_denied" ? L("Logging in was cancelled.") : L("Home Assistant said: \(error).")
        }
        guard value("state") == login.state, let code = value("code"), !code.isEmpty else {
            return L("The answer from Home Assistant didn't match. Try again.")
        }

        guard let tokenURL = url(base: login.base, path: "/auth/token") else { return L("Couldn't log in.") }
        let form = ["grant_type": "authorization_code", "code": code, "client_id": clientID,
                    "code_verifier": login.verifier]
        guard let answer = try? await postForm(form, to: tokenURL),
              let json = try? JSONSerialization.jsonObject(with: answer.data) as? [String: Any],
              let accessToken = json["access_token"] as? String else {
            return L("Home Assistant didn't give Budget access. Try logging in again.")
        }
        let refreshToken = json["refresh_token"] as? String

        // Log in at the address that worked, then try the others.
        let problem = await register(token: accessToken, bases: [login.base] + bases.filter { $0 != login.base })

        // The webhook needs no token: revoke it, so nothing that can control Home Assistant is left behind.
        if let refreshToken, let revokeURL = url(base: login.base, path: "/auth/revoke") {
            _ = try? await postForm(["token": refreshToken], to: revokeURL)
        }
        return problem
    }

    private static func postForm(_ fields: [String: String], to url: URL) async throws -> (data: Data, status: Int) {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let body = fields.map { key, value in
            key + "=" + (value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")
        }.joined(separator: "&")
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(body.utf8)
        request.timeoutInterval = 15
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else { throw URLError(.userAuthenticationRequired) }
        return (data, status)
    }

    nonisolated private static func randomString() -> String {
        Data((0..<32).map { _ in UInt8.random(in: 0...255) }).base64URLEncoded
    }

    /// Forgets the connection. The device stays in Home Assistant until you delete it there.
    static func disconnect() {
        registration = nil
        UserDefaults.standard.set(false, forKey: enabledKey)
        UserDefaults.standard.removeObject(forKey: lastErrorKey)
        UserDefaults.standard.removeObject(forKey: lastSentKey)
        scheduleBackgroundRefresh()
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

    /// Sends the sensors now. Skipped when nothing changed since the last time (unless `force`).
    /// Returns nil when it was sent (or didn't need to be), otherwise what went wrong.
    @discardableResult
    static func send(force: Bool = false) async -> String? {
        guard isEnabled || force else { return nil }
        guard let registration else { return L("Connect Budget to Home Assistant first.") }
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
        guard let data = try? snapshot.json(),
              let summary = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return L("The summary couldn't be made.")
        }
        let sensors = HomeAssistantSensors.make(from: summary)

        // Leaving the app gives only a few seconds; ask iOS for a little more to finish sending.
        let background = UIApplication.shared.beginBackgroundTask(withName: "Home Assistant")
        defer {
            if background != .invalid {
                UIApplication.shared.endBackgroundTask(background)
            }
        }

        let problem = await deliver(sensors, registration: registration)
        if let problem {
            defaults.set(problem, forKey: lastErrorKey)
            return problem
        }
        defaults.set(Date.now.timeIntervalSince1970, forKey: lastSentKey)
        defaults.set(hash, forKey: lastHashKey)
        defaults.removeObject(forKey: lastErrorKey)
        return nil
    }

    /// Registers the sensors when needed, then updates them all in one message.
    private static func deliver(_ sensors: [[String: Any]], registration: Registration) async -> String? {
        let defaults = UserDefaults.standard
        if defaults.integer(forKey: sensorsVersionKey) < HomeAssistantSensors.version {
            for sensor in sensors {
                if let problem = await webhook(["type": "register_sensor", "data": sensor], registration).problem {
                    return problem
                }
            }
            defaults.set(HomeAssistantSensors.version, forKey: sensorsVersionKey)
        }

        let update: [String: Any] = ["type": "update_sensor_states",
                                     "data": sensors.map(HomeAssistantSensors.update)]
        let result = await webhook(update, registration)
        if let problem = result.problem { return problem }
        // A sensor deleted in Home Assistant comes back as "not registered": register it again.
        let missing = HomeAssistantSensors.notRegistered(in: result.json)
        guard !missing.isEmpty else { return nil }
        for sensor in sensors where missing.contains(sensor["unique_id"] as? String ?? "") {
            if let problem = await webhook(["type": "register_sensor", "data": sensor], registration).problem {
                return problem
            }
        }
        return nil
    }

    /// Posts to the webhook: at home first, then through Home Assistant Cloud or the address away from home.
    private static func webhook(_ message: [String: Any], _ registration: Registration)
        async -> (problem: String?, json: [String: Any]?) {
        guard let body = try? JSONSerialization.data(withJSONObject: message) else {
            return (L("The summary couldn't be made."), nil)
        }
        let path = "/api/webhook/" + registration.webhookID
        var targets: [(url: URL, timeout: TimeInterval)] = []
        if let local = url(base: localURL, path: path) { targets.append((local, 6)) }
        if let cloud = registration.cloudhookURL.flatMap(URL.init(string:)) { targets.append((cloud, 15)) }
        if let remote = registration.remoteUIURL.flatMap({ url(base: $0, path: path) }) { targets.append((remote, 15)) }
        if let remote = url(base: remoteURL, path: path) { targets.append((remote, 15)) }

        var problems: [String] = []
        for target in targets {
            if Task.isCancelled { return ("Cancelled.", nil) }
            var request = URLRequest(url: target.url)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = body
            request.timeoutInterval = target.timeout
            let host = target.url.host ?? "Home Assistant"
            do {
                let (data, response) = try await URLSession.shared.data(for: request)
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                if status == 410 {
                    // Budget was deleted from Home Assistant.
                    self.registration = nil
                    UserDefaults.standard.set(false, forKey: enabledKey)
                    return ("Budget was removed from Home Assistant. Connect again with a new token.", nil)
                }
                guard (200..<300).contains(status) else {
                    problems.append("\(host): Home Assistant answered \(status).")
                    continue
                }
                return (nil, try? JSONSerialization.jsonObject(with: data) as? [String: Any])
            } catch {
                problems.append("\(host): \(error.localizedDescription)")
            }
        }
        return (problems.joined(separator: "\n"), nil)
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
        let syncsBank = StoreSafety.openError == nil && BankSync.syncsInBackground(context: BudgetApp.container.mainContext)
        guard isConfigured || syncsBank else {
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
                let context = BudgetApp.container.mainContext
                // After payday the new period has to exist before its numbers can be sent.
                PeriodManager.ensureCurrentPeriod(context: context)
                if BankSync.syncsInBackground(context: context) {
                    // Also sends budget alerts, and gives the weekly summary fresh numbers.
                    await BankSync.syncIfNeeded(context: context, background: true)
                    Notifications.reschedule(context: context)
                }
            }
            let problem = isConfigured ? await send() : nil
            task.setTaskCompleted(success: problem == nil)
        }
        task.expirationHandler = {
            work.cancel()
        }
    }
}

// MARK: - Sensors in Home Assistant

/// The sensors of the "Budget" device, made from the summary (snake_case keys, as sent).
enum HomeAssistantSensors {
    /// Raise when a sensor is added or its name, unit or icon changes: they're registered again.
    static let version = 4

    struct Definition {
        let id: String
        let name: String
        let key: String
        let icon: String
        var unit: String? = nil
        var deviceClass: String? = nil
        var stateClass: String? = nil
    }

    static func definitions(currency: String) -> [Definition] {
        [
            Definition(id: "left_to_spend", name: "Left to spend", key: "left_to_spend", icon: "wallet",
                       unit: currency, deviceClass: "monetary"),
            Definition(id: "per_day", name: "Per day", key: "per_day", icon: "calendar-today",
                       unit: currency, deviceClass: "monetary"),
            Definition(id: "spent", name: "Spent", key: "spent", icon: "cart",
                       unit: currency, deviceClass: "monetary"),
            Definition(id: "left_at_payday", name: "Left at payday", key: "left_at_payday", icon: "check-circle",
                       unit: currency, deviceClass: "monetary"),
            Definition(id: "free_to_spend", name: "Free to spend", key: "free_to_spend", icon: "wallet-outline",
                       unit: currency, deviceClass: "monetary"),
            Definition(id: "still_going_out", name: "Still going out", key: "still_going_out",
                       icon: "cash-minus", unit: currency, deviceClass: "monetary"),
            Definition(id: "rest_of_budgets", name: "Rest of budgets", key: "rest_of_budgets", icon: "chart-donut",
                       unit: currency, deviceClass: "monetary"),
            Definition(id: "money_now", name: "Money now", key: "money_now", icon: "bank",
                       unit: currency, deviceClass: "monetary"),
            Definition(id: "bank", name: "Bank", key: "bank_balance", icon: "bank",
                       unit: currency, deviceClass: "monetary"),
            Definition(id: "cash", name: "Cash", key: "cash", icon: "cash",
                       unit: currency, deviceClass: "monetary"),
            Definition(id: "days_to_payday", name: "Days to payday", key: "days_left", icon: "calendar-clock",
                       unit: "d", deviceClass: "duration", stateClass: "measurement"),
            Definition(id: "to_check", name: "To check", key: "to_check", icon: "alert-circle-outline",
                       stateClass: "measurement"),
            Definition(id: "card_overview", name: "Card overview", key: "overview", icon: "view-dashboard"),
            Definition(id: "card_budgets", name: "Card budgets", key: "budgets", icon: "chart-bar"),
            Definition(id: "card_goals", name: "Card goals", key: "goals", icon: "piggy-bank"),
            // Section cards: their names are the titles on the screen ("Budget Money" and so on).
            Definition(id: "card_money", name: "Money", key: "money", icon: "bank"),
            Definition(id: "card_payday", name: "Until payday", key: "payday", icon: "calendar-clock"),
            Definition(id: "card_going_out", name: "Going out", key: "going_out", icon: "cash-minus"),
            Definition(id: "card_transactions_1", name: "Card transactions 1", key: "transactions1",
                       icon: "format-list-bulleted"),
            Definition(id: "card_transactions_2", name: "Card transactions 2", key: "transactions2",
                       icon: "format-list-bulleted"),
            Definition(id: "card_transactions_3", name: "Card transactions 3", key: "transactions3",
                       icon: "format-list-bulleted"),
            Definition(id: "transactions", name: "Transactions", key: "transactions", icon: "receipt-text",
                       stateClass: "measurement"),
        ]
    }

    /// Entity IDs as Home Assistant usually makes them from "Budget" + the sensor's name.
    static func entityIDs(currency: String = "EUR") -> [String] {
        definitions(currency: currency).map { "sensor.budget_" + slug($0.name) }
    }

    /// "Until payday" → "until_payday", the way Home Assistant makes entity IDs from names.
    static func slug(_ name: String) -> String {
        name.lowercased()
            .map { $0.isLetter || $0.isNumber ? String($0) : "_" }
            .joined()
            .split(separator: "_").joined(separator: "_")
    }

    /// Everything `register_sensor` needs, for every sensor.
    static func make(from summary: [String: Any]) -> [[String: Any]] {
        let currency = summary["currency"] as? String ?? "EUR"
        let tessera = summary["tessera"] as? [String: Any] ?? [:]
        let updated = summary["updated"] as? String ?? ""
        return definitions(currency: currency).map { definition in
            var sensor: [String: Any] = [
                "type": "sensor",
                "unique_id": definition.id,
                "name": definition.name,
                "icon": "mdi:" + definition.icon,
            ]
            if let unit = definition.unit { sensor["unit_of_measurement"] = unit }
            if let deviceClass = definition.deviceClass { sensor["device_class"] = deviceClass }
            if let stateClass = definition.stateClass { sensor["state_class"] = stateClass }

            if definition.id == "transactions" {
                // How many this period; the list itself as an attribute (for a Home Assistant dashboard).
                let items = summary["transactions"] as? [[String: Any]] ?? []
                sensor["state"] = items.count
                sensor["attributes"] = ["items": items]
            } else if definition.id.hasPrefix("card_") {
                // Tessera's Custom card reads its parts from the "elements" attribute.
                sensor["state"] = updated
                sensor["attributes"] = ["elements": tessera[definition.key] as? [String] ?? []]
            } else {
                // A number, or "unavailable" when Budget doesn't know it (like money now without a bank).
                sensor["state"] = summary[definition.key] ?? "unavailable"
                if definition.id == "left_to_spend" {
                    var attributes: [String: Any] = [:]
                    for key in ["period", "period_start", "period_end", "next_payday", "income", "fixed_costs",
                                "planned", "carried_over", "budgets_total", "budgets_left", "categories",
                                "goals", "updated", "has_period", "uses_budgets", "forecast_left"] {
                        if let value = summary[key] { attributes[key] = value }
                    }
                    sensor["attributes"] = attributes
                }
            }
            return sensor
        }
    }

    /// The fields `update_sensor_states` takes from a sensor (name and unit aren't allowed there).
    static func update(_ sensor: [String: Any]) -> [String: Any] {
        var item: [String: Any] = [:]
        for key in ["type", "unique_id", "state", "icon", "attributes"] {
            if let value = sensor[key] { item[key] = value }
        }
        return item
    }

    /// IDs of the sensors Home Assistant says aren't registered.
    static func notRegistered(in answer: [String: Any]?) -> Set<String> {
        guard let answer else { return [] }
        var ids: Set<String> = []
        for (id, value) in answer {
            guard let result = value as? [String: Any], result["success"] as? Bool == false,
                  let error = result["error"] as? [String: Any],
                  error["code"] as? String == "not_registered" else { continue }
            ids.insert(id)
        }
        return ids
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

    struct Transaction: Encodable, Equatable {
        var date: String
        var name: String
        var amount: Double
        var category: String
        var icon: String
        var cash: Bool
        var toCheck: Bool
    }

    struct Tessera: Encodable, Equatable {
        var overview: [String]
        var budgets: [String]
        var goals: [String]
        /// The overview split into sections, each its own tile with its own title.
        var money: [String] = []
        var payday: [String] = []
        var goingOut: [String] = []
        /// The newest transactions, 8 per card (empty unless you send transactions).
        var transactions1: [String] = []
        var transactions2: [String] = []
        var transactions3: [String] = []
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
    /// Free to spend per day until payday, as on Home ("Can I make it?").
    var perDay: Double
    /// As on Home: money now − still going out − (rest of your budgets, if you chose "Use my budgets").
    /// Nil while Budget doesn't know your money.
    var leftAtPayday: Double?
    /// Money now − still going out: what you can spend before payday if you don't use your budgets.
    var freeToSpend: Double?
    /// Fixed costs and planned payments that still have to go out this period.
    var stillGoingOut: Double
    /// What's left of this period's budgets.
    var restOfBudgets: Double
    /// Whether "Left at payday" counts your budgets (the choice on Home).
    var usesBudgets: Bool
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
    /// This period's expenses, newest first (at most 100). Nil unless you send transactions.
    var transactions: [Transaction]?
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
            let planned = (try? context.fetch(FetchDescriptor<PlannedPayment>())) ?? []
            let cashTotal = CashWallet.balance(expenses: expenses, withdrawals: withdrawals, planned: planned)
            bank = bankTotal?.double
            cash = cashTotal.double
            moneyNow = ((bankTotal ?? 0) + cashTotal).double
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
                spent: 0, leftToSpend: 0, perDay: 0, leftAtPayday: nil, freeToSpend: nil, stillGoingOut: 0,
                restOfBudgets: 0, usesBudgets: true, forecastLeft: nil, budgetsTotal: 0, budgetsLeft: 0,
                toCheck: toCheck, bankBalance: bank, cash: cash, moneyNow: moneyNow, categories: [],
                goals: goalItems, transactions: nil,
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
        let forecast = Insights.forecast(period: current, spent: spent, carried: carried)

        // The numbers of "Can I make it?" on Home.
        let planned = (try? context.fetch(FetchDescriptor<PlannedPayment>(sortBy: [SortDescriptor(\.date)]))) ?? []
        let templates = (try? context.fetch(FetchDescriptor<FixedCostTemplate>())) ?? []
        let next = periods.first { $0.startDate >= current.endDate }
        let survival = SurvivalNumbers.make(current: current, next: next, expenses: expenses, planned: planned,
                                            templates: templates, categories: categories,
                                            withdrawals: withdrawals, connections: connections,
                                            periods: periods, goals: goals,
                                            trips: (try? context.fetch(FetchDescriptor<TripBudget>())) ?? [])
        let usesBudgets = UserDefaults.standard.object(forKey: HomeAssistant.homeUsesBudgetsKey) as? Bool ?? true
        let moneyKnown = Money.isKnown(connections: connections)
        let leftAtPayday = moneyKnown ? survival.leftAtPayday(useBudgets: usesBudgets) : nil
        let free = moneyKnown ? survival.leftAtPayday(useBudgets: false) : nil
        // Per day: with the same choice as what's left at payday (as on Home), or from what's left to
        // spend while your money isn't known.
        let perDayBase = moneyKnown
            ? survival.spendable(usesBudgets: usesBudgets && current.totalBudgets > 0) : left
        let perDay = perDayBase > 0 ? (perDayBase / Decimal(daysLeft)).roundedToCents : 0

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
        let budgetsLeft = PeriodManager.restOfBudgets(in: current, categories: categories, expenses: expenses).double

        var transactionItems: [Transaction]?
        var tessera = Tessera(overview: [], budgets: [], goals: [])
        if HomeAssistant.sendTransactions {
            let items = expenses
                .filter { current.contains($0.date) }
                .sorted { ($0.date, $0.createdAt) > ($1.date, $1.createdAt) }
                .prefix(100)
                .map { expense in
                    Transaction(date: day(expense.date),
                                name: expense.title,
                                amount: expense.money.double,
                                category: expense.category?.name ?? "",
                                icon: TesseraCard.icon(for: expense.category?.icon ?? "tag"),
                                cash: expense.isCash, toCheck: expense.needsReview)
                }
            transactionItems = Array(items)
            let colours = Dictionary(categories.map { ($0.name, $0.colorName) }, uniquingKeysWith: { first, _ in first })
            let rows = TesseraCard.transactions(Array(items.prefix(24)), colours: colours, currency: currency)
            tessera.transactions1 = Array(rows.prefix(8))
            tessera.transactions2 = Array(rows.dropFirst(8).prefix(8))
            tessera.transactions3 = Array(rows.dropFirst(16).prefix(8))
        }

        let shownCategories = categoryItems.filter { !HomeAssistant.hiddenCategories.contains($0.name) }
        let numbers = TesseraCard.Overview(
            leftAtPayday: leftAtPayday?.double, leftToSpend: left.double, perDay: perDay.double,
            daysLeft: daysLeft, daysTotal: daysTotal, bank: bank, cash: cash, moneyNow: moneyNow,
            splitMoney: HomeAssistant.splitMoney, stillGoingOut: survival.stillGoingOut.double,
            restOfBudgets: usesBudgets ? survival.restOfBudgets.double : nil, toCheck: toCheck)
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
            leftAtPayday: leftAtPayday?.double,
            freeToSpend: free?.double,
            stillGoingOut: survival.stillGoingOut.double,
            restOfBudgets: survival.restOfBudgets.double,
            usesBudgets: usesBudgets,
            forecastLeft: forecast?.left.double,
            budgetsTotal: budgetsTotal,
            budgetsLeft: budgetsLeft,
            toCheck: toCheck,
            bankBalance: bank,
            cash: cash,
            moneyNow: moneyNow,
            categories: categoryItems,
            goals: goalItems,
            transactions: transactionItems,
            tessera: Tessera(overview: TesseraCard.overview(numbers, currency: currency),
                             budgets: TesseraCard.budgets(shownCategories, currency: currency),
                             goals: TesseraCard.goals(goalItems, currency: currency),
                             money: TesseraCard.money(numbers, currency: currency),
                             payday: TesseraCard.payday(numbers, currency: currency),
                             goingOut: TesseraCard.goingOut(numbers, currency: currency),
                             transactions1: tessera.transactions1, transactions2: tessera.transactions2,
                             transactions3: tessera.transactions3),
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
        let full = clean(label).count
        let withIcon = fitted(icon: icon)
        if icon.isEmpty || withIcon.kept == full { return withIcon.text }
        // The whole name without the icon beats a cut-off name with it.
        let withoutIcon = fitted(icon: "")
        if withoutIcon.kept == full { return withoutIcon.text }
        // Both cut: keep the icon while the name stays readable.
        return withIcon.kept >= min(10, full) ? withIcon.text : withoutIcon.text
    }

    /// An amount with cents and a decimal comma: 1234.5 → "1234,50". No thousands separator:
    /// the Custom card reads "1.234,50" as 1.234 for its bars.
    static func amount(_ value: Double) -> String {
        guard value.isFinite else { return "0,00" }
        let cents = Int((value * 100).rounded())
        let sign = cents < 0 ? "-" : ""
        let whole = abs(cents) / 100
        let rest = abs(cents) % 100
        return sign + String(whole) + "," + (rest < 10 ? "0" : "") + String(rest)
    }

    /// A budget in a unit, short when it has no cents: 300 → "300", 299.5 → "299,50".
    static func budgetAmount(_ value: Double) -> String {
        let text = amount(value)
        return text.hasSuffix(",00") ? String(text.dropLast(3)) : text
    }

    /// Green when fine, orange near the limit, red over it.
    static func colour(used percent: Int) -> String {
        percent > 100 ? "red" : (percent >= 80 ? "orange" : "green")
    }

    /// The numbers of Home's "Can I make it?" for the overview card.
    struct Overview {
        /// Nil while Budget doesn't know your money: then "Left to spend" is shown instead.
        var leftAtPayday: Double?
        var leftToSpend: Double
        var perDay: Double
        var daysLeft: Int
        var daysTotal: Int
        var bank: Double?
        var cash: Double?
        var moneyNow: Double?
        /// Bank and cash as two values, or one "Money now".
        var splitMoney: Bool
        var stillGoingOut: Double
        /// Nil when Home is set to "Spend nothing more".
        var restOfBudgets: Double?
        var toCheck: Int
    }

    /// Section card "Money": bank, cash and the two together, side by side.
    static func money(_ numbers: Overview, currency: String) -> [String] {
        guard let total = numbers.moneyNow else {
            return [part("text", value: "Fill in your money in Budget")]
        }
        var parts: [String] = []
        if let bank = numbers.bank {
            parts.append(part("value", value: amount(bank), unit: currency, label: "Bank", colour: "blue", icon: "bank"))
        }
        if let cash = numbers.cash {
            parts.append(part("value", value: amount(cash), unit: currency, label: "Cash", colour: "mint", icon: "cash"))
        }
        parts.append(part("value", value: amount(total), unit: currency, label: "Total",
                          colour: total >= 0 ? "green" : "red", icon: "wallet"))
        return parts
    }

    /// Section card "Until payday": left at payday, per day and the days to go.
    static func payday(_ numbers: Overview, currency: String) -> [String] {
        var parts: [String] = []
        if let left = numbers.leftAtPayday {
            parts.append(part("value", value: amount(left), unit: currency, label: "Left at payday",
                              colour: left >= 0 ? "green" : "red", icon: left >= 0 ? "check-circle" : "alert"))
        } else {
            parts.append(part("value", value: amount(numbers.leftToSpend), unit: currency, label: "Left to spend",
                              colour: numbers.leftToSpend >= 0 ? "green" : "red", icon: "wallet"))
        }
        parts.append(part("value", value: amount(numbers.perDay), unit: currency, label: "Per day",
                          colour: "blue", icon: "calendar-today"))
        parts.append(part("value", value: String(numbers.daysLeft), unit: numbers.daysLeft == 1 ? "day" : "days",
                          label: "To payday", colour: "blue", icon: "calendar-clock"))
        return parts
    }

    /// Section card "Going out": fixed costs and planned payments still to pay, the rest of your budgets,
    /// and what's waiting to be checked.
    static func goingOut(_ numbers: Overview, currency: String) -> [String] {
        var parts = [part("value", value: amount(numbers.stillGoingOut), unit: currency, label: "Still going out",
                          colour: "orange", icon: "cash-minus")]
        if let rest = numbers.restOfBudgets {
            parts.append(part("value", value: amount(rest), unit: currency, label: "Rest of budgets",
                              colour: "purple", icon: "chart-donut"))
        }
        parts.append(part("value", value: String(numbers.toCheck), label: "To check",
                          colour: numbers.toCheck > 0 ? "orange" : "green",
                          icon: numbers.toCheck > 0 ? "alert-circle-outline" : "check-circle-outline"))
        return parts
    }

    static func overview(_ numbers: Overview, currency: String) -> [String] {
        var parts: [String] = []
        if let left = numbers.leftAtPayday {
            parts.append(part("value", value: amount(left), unit: currency, label: "Left at payday",
                              colour: left >= 0 ? "green" : "red",
                              icon: left >= 0 ? "check-circle" : "alert"))
        } else {
            parts.append(part("value", value: amount(numbers.leftToSpend), unit: currency, label: "Left to spend",
                              colour: numbers.leftToSpend >= 0 ? "green" : "red", icon: "wallet"))
        }
        parts.append(part("value", value: amount(numbers.perDay), unit: currency, label: "Per day",
                          colour: "blue", icon: "calendar-today"))
        parts.append(part("value", value: String(numbers.daysLeft), unit: numbers.daysLeft == 1 ? "day" : "days",
                          label: "To payday", colour: "blue", icon: "calendar-clock"))
        if numbers.splitMoney {
            if let bank = numbers.bank {
                parts.append(part("value", value: amount(bank), unit: currency, label: "Bank",
                                  colour: "blue", icon: "bank"))
            }
            if let cash = numbers.cash {
                parts.append(part("value", value: amount(cash), unit: currency, label: "Cash",
                                  colour: "mint", icon: "cash"))
            }
        } else if let money = numbers.moneyNow {
            parts.append(part("value", value: amount(money), unit: currency, label: "Money now",
                              colour: "blue", icon: "bank"))
        }
        if numbers.leftAtPayday != nil {
            parts.append(part("value", value: amount(numbers.stillGoingOut), unit: currency, label: "Still going out",
                              colour: "orange", icon: "cash-minus"))
            if let rest = numbers.restOfBudgets {
                parts.append(part("value", value: amount(rest), unit: currency, label: "Rest of budgets",
                                  colour: "purple", icon: "chart-donut"))
            }
        }
        if numbers.toCheck > 0 {
            parts.append(part("value", value: String(numbers.toCheck), label: "To check",
                              colour: "orange", icon: "alert-circle-outline"))
        }
        return Array(parts.prefix(maxParts))
    }

    /// A bar per budget: spent, from 0 to the budget. The largest budgets when there are more than 8.
    static func budgets(_ categories: [HomeAssistantSnapshot.Category], currency: String) -> [String] {
        let shown = categories.count > maxParts
            ? Set(categories.sorted { $0.budget > $1.budget }.prefix(maxParts).map(\.name))
            : Set(categories.map(\.name))
        return categories.filter { shown.contains($0.name) }.prefix(maxParts).map { category in
            // "212 / 300 €": spent, then the budget.
            part("bar", value: amount(category.spent), unit: "/ " + budgetAmount(category.budget) + " " + currency,
                 label: category.name,
                 colour: colour(used: category.percent), icon: category.icon,
                 range: (0, max(Int(category.budget.rounded(.up)), 1)))
        }
    }

    /// A row per transaction: "6 Dec Albert Heijn" at the left, the amount at the right.
    /// In the colour of its category; orange while it still has to be checked.
    static func transactions(_ items: [HomeAssistantSnapshot.Transaction], colours: [String: String],
                             currency: String) -> [String] {
        items.map { item in
            let date = DateFormatting.shortDay(item.date)
            let tint = item.toCheck ? "orange" : colour(forCategoryColour: colours[item.category] ?? "gray")
            return part("row", value: amount(item.amount), unit: currency, label: date + " " + item.name,
                        colour: tint, icon: item.icon)
        }
    }

    /// Tessera's colour for a category colour of the app.
    static func colour(forCategoryColour name: String) -> String {
        switch name {
        case "green", "mint", "blue", "purple", "pink", "red", "orange", "yellow", "gray": return name
        case "teal": return "mint"
        case "indigo": return "blue"
        case "brown": return "orange"
        default: return "gray"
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
        // The rest of the icon library
        "fork.knife.circle": "silverware-fork-knife", "cup.and.heat.waves": "coffee",
        "waterbottle": "bottle-soda", "refrigerator": "fridge", "oven": "stove", "stove": "stove",
        "microwave": "microwave", "cooktop": "stove", "house.lodge": "home-variant",
        "house.and.flag": "home-map-marker", "building": "office-building", "building.2": "city",
        "chair": "chair-rolling", "chair.lounge": "seat-recline-extra", "table.furniture": "table-furniture",
        "lamp.desk": "desk-lamp", "lamp.table": "lamp", "lamp.ceiling": "ceiling-light",
        "chandelier": "ceiling-light", "fan": "fan", "air.conditioner.horizontal": "air-conditioner",
        "heater.vertical": "radiator", "humidifier": "air-humidifier", "fireplace": "fireplace",
        "dryer": "tumble-dryer", "dishwasher": "dishwasher", "sink": "faucet", "toilet": "toilet",
        "shower": "shower", "bathtub": "bathtub", "pipe.and.drop": "pipe", "powerplug": "power-plug",
        "door.left.hand.closed": "door", "door.garage.closed": "garage",
        "window.vertical.closed": "window-closed-variant", "curtains.closed": "curtains-closed",
        "blinds.vertical.closed": "blinds", "stairs": "stairs", "lock": "lock", "mailbox": "mailbox",
        "trash": "trash-can", "arrow.3.trianglepath": "recycle", "videoprojector": "projector",
        "web.camera": "webcam", "screwdriver": "screwdriver", "wrench.adjustable": "wrench",
        "paintbrush.pointed": "brush", "level": "spirit-level", "ruler": "ruler", "camera.macro": "flower",
        "sprinkler.and.droplets": "sprinkler", "shovel": "shovel", "ladder": "ladder", "car.2": "car-multiple",
        "car.side": "car-side", "suv.side": "car-estate", "truck.box": "truck",
        "truck.pickup.side": "car-pickup", "convertible.side": "car-convertible", "ev.charger": "ev-station",
        "engine.combustion": "engine", "oilcan": "oil", "steeringwheel": "steering", "tire": "tire",
        "parkingsign": "parking", "licenseplate": "card-text", "bus.doubledecker": "bus-double-decker",
        "train.side.front.car": "train", "cablecar": "gondola", "moped": "moped", "motorcycle": "motorbike",
        "figure.walk": "walk", "taxi": "taxi", "signpost.right": "sign-direction", "helmet": "racing-helmet",
        "airplane.departure": "airplane-takeoff", "airplane.arrival": "airplane-landing",
        "suitcase.rolling": "bag-suitcase", "tent.2": "tent", "mountain.2": "image-filter-hdr",
        "water.waves": "waves", "snowflake": "snowflake", "mappin.and.ellipse": "map-marker",
        "location": "navigation-variant", "globe.europe.africa": "earth", "safari": "compass",
        "binoculars": "binoculars", "wallet.pass": "ticket-confirmation", "cart.badge.plus": "cart-plus",
        "jacket": "hanger", "coat": "hanger", "hat.widebrim": "hat-fedora", "hat.cap": "hat-fedora",
        "shoe.2": "shoe-sneaker", "sunglasses": "sunglasses", "watch.analog": "watch", "applewatch": "watch",
        "barcode": "barcode", "qrcode": "qrcode", "diamond": "diamond-stone", "duffle.bag": "bag-carry-on",
        "cross": "hospital", "cross.vial": "test-tube", "pill": "pill", "syringe": "needle",
        "ivfluid.bag": "iv-bag", "medical.thermometer": "thermometer", "inhaler": "lungs",
        "allergens": "flower-pollen", "eye": "eye", "ear": "ear-hearing", "hearingdevice.ear": "ear-hearing",
        "mouth": "lipstick", "mustache": "mustache", "lungs": "lungs", "brain": "brain",
        "waveform.path.ecg": "heart-pulse", "bolt.heart": "heart-flash", "figure.mind.and.body": "meditation",
        "bubbles.and.sparkles": "chart-bubble", "hands.and.sparkles": "hand-wash",
        "hands.sparkles": "hand-wash", "face.smiling": "emoticon-happy", "zzz": "sleep",
        "figure.strengthtraining.traditional": "weight-lifter", "figure.pool.swim": "swim",
        "figure.outdoor.cycle": "bike", "figure.indoor.cycle": "bike", "figure.climbing": "carabiner",
        "figure.tennis": "tennis", "figure.badminton": "badminton", "figure.table.tennis": "table-tennis",
        "figure.golf": "golf", "figure.soccer": "soccer", "figure.basketball": "basketball",
        "figure.volleyball": "volleyball", "figure.hockey": "hockey-sticks", "figure.boxing": "boxing-glove",
        "figure.martial.arts": "karate", "figure.dance": "dance-ballroom", "figure.skiing.downhill": "ski",
        "figure.snowboarding": "snowboard", "figure.skating": "skate", "figure.surfing": "surfing",
        "figure.sailing": "sail-boat", "figure.fishing": "fish", "figure.equestrian.sports": "horse-human",
        "figure.bowling": "bowling", "basketball": "basketball", "volleyball": "volleyball",
        "football": "football", "baseball": "baseball", "tennis.racket": "tennis", "hockey.puck": "hockey-puck",
        "skateboard": "skateboard", "skis": "ski", "surfboard": "surfing", "oar.2.crossed": "rowing",
        "sportscourt": "soccer-field", "trophy": "trophy", "medal": "medal", "flag.checkered": "flag-checkered",
        "arcade.stick.console": "gamepad-variant", "dice": "dice-multiple",
        "checkerboard.rectangle": "checkerboard", "suit.spade": "cards-spade", "suit.club": "cards-club",
        "play.rectangle": "play-box", "play.circle": "play-circle", "music.mic": "microphone",
        "pianokeys": "piano", "radio": "radio", "hifispeaker": "speaker", "books.vertical": "bookshelf",
        "magazine": "book-open-page-variant", "newspaper": "newspaper",
        "theatermask.and.paintbrush": "drama-masks", "photo": "image", "video": "video", "balloon": "balloon",
        "balloon.2": "balloon", "fireworks": "firework", "wand.and.stars": "auto-fix",
        "laser.burst": "laser-pointer", "figure.socialdance": "dance-ballroom", "moon.stars": "weather-night",
        "person.3": "account-group", "figure.2": "human-male-female",
        "figure.and.child.holdinghands": "human-male-child", "figure.child": "human-child",
        "heart.square": "heart-box", "suit.heart": "cards-heart", "hands.clap": "hand-clap",
        "hand.thumbsup": "thumb-up", "hand.wave": "hand-wave", "studentdesk": "desk",
        "pencil.and.ruler": "pencil-ruler", "pencil": "pencil", "hare": "rabbit", "tortoise": "turtle",
        "lizard": "snake", "ladybug": "ladybug", "ant": "bug", "eurosign": "currency-eur",
        "dollarsign.circle": "currency-usd", "sterlingsign.circle": "currency-gbp",
        "yensign.circle": "currency-jpy", "bitcoinsign.circle": "bitcoin", "wallet.bifold": "wallet",
        "chart.pie": "chart-pie", "chart.bar": "chart-bar", "arrow.left.arrow.right": "swap-horizontal",
        "eurosign.arrow.circlepath": "cash-refund", "arrow.triangle.2.circlepath": "sync",
        "checkmark.shield": "shield-check", "lifepreserver": "lifebuoy", "list.clipboard": "clipboard-list",
        "signature": "signature", "scalemass": "weight", "hourglass": "timer-sand",
        "lock.shield": "shield-lock", "case": "briefcase-variant", "folder": "folder", "archivebox": "archive",
        "paperclip": "paperclip", "desktopcomputer": "desktop-tower-monitor", "ipad": "tablet",
        "airpods": "earbuds", "printer": "printer", "keyboard": "keyboard", "computermouse": "mouse",
        "cpu": "cpu-64-bit", "externaldrive": "harddisk", "server.rack": "server",
        "wifi.router": "router-wireless", "antenna.radiowaves.left.and.right": "antenna", "simcard": "sim",
        "paperplane": "send", "message": "message", "bubble.left.and.bubble.right": "forum", "cloud": "cloud",
        "app.badge": "apps", "gearshape": "cog", "cable.connector": "cable-data", "battery.100": "battery",
        "terminal": "console", "megaphone": "bullhorn", "sunrise": "weather-sunset-up",
        "cloud.sun": "weather-partly-cloudy", "cloud.rain": "weather-rainy", "wind": "weather-windy",
        "rainbow": "looks", "thermometer.medium": "thermometer", "bell": "bell", "bookmark": "bookmark",
        "pin": "pin", "target": "target", "alarm": "alarm", "stopwatch": "timer", "atom": "atom",
        "infinity": "infinity", "number": "pound", "circle": "circle-outline", "square": "square-outline",
        "triangle": "triangle-outline", "hexagon": "hexagon-outline", "seal": "decagram",
        "checkmark.seal": "check-decagram", "exclamationmark.triangle": "alert",
        "questionmark.circle": "help-circle", "ellipsis": "dots-horizontal",
    ]
}

extension Data {
    /// Base64 without padding, with - and _ (for URLs, like PKCE needs).
    var base64URLEncoded: String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

/// "2026-12-06" → "6 Dec" (in English, like the rest of the screen).
enum DateFormatting {
    static func shortDay(_ isoDay: String) -> String {
        let parts = isoDay.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, (1...12).contains(parts[1]) else { return isoDay }
        let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
        return "\(parts[2]) \(months[parts[1] - 1])"
    }
}
