import Foundation
import SwiftData

// MARK: - Normalized transaction

struct FetchedTransaction: Identifiable, Hashable {
    /// Bank transaction ID (or a stable fallback), used to skip duplicates.
    private(set) var id: String
    let date: Date
    /// Always positive, in your own currency once it comes out of `BankLink.fetchTransactions`.
    private(set) var amount: Decimal
    /// What was paid in another currency (empty for payments in your own).
    private(set) var originalAmount: Decimal = 0
    private(set) var originalCurrency = ""
    let isDebit: Bool
    let counterparty: String
    let details: String
    let counterpartyIBAN: String
    let accountName: String
    let currency: String
    /// Not booked yet ("pending" at the bank, e.g. a card payment the shop hasn't settled).
    /// Its ID and sometimes its amount and date change once it's booked.
    let isPending: Bool
    /// The shop's merchant category code (ISO 18245), empty when the bank doesn't send one.
    let mcc: String

    var merchantKey: String { MerchantKey.make(counterparty) }
    /// The bank didn't say who was paid (Trade Republic only gives the amount and the day).
    var isNameless: Bool { merchantKey.isEmpty }
    /// What the categoriser looks at.
    var categoryText: String { isNameless ? details : counterparty + " " + details }

    /// The same payment with another ID.
    func with(id newID: String) -> FetchedTransaction {
        var copy = self
        copy.id = newID
        return copy
    }

    /// The same payment in your own currency.
    func converted(to newAmount: Decimal, from currency: String) -> FetchedTransaction {
        var copy = self
        copy.originalAmount = amount
        copy.originalCurrency = currency
        copy.amount = newAmount
        return copy
    }

    init(id: String, date: Date, amount: Decimal, isDebit: Bool, counterparty: String, details: String = "",
         counterpartyIBAN: String = "", accountName: String = "", currency: String = "EUR", isPending: Bool = false,
         mcc: String = "") {
        self.id = id
        self.date = date
        self.amount = amount
        self.isDebit = isDebit
        self.counterparty = counterparty
        self.details = details
        self.counterpartyIBAN = counterpartyIBAN
        self.accountName = accountName
        self.currency = currency
        self.isPending = isPending
        self.mcc = mcc
    }

    init?(_ transaction: BankTransaction, account: BankAccountLink) {
        let status = transaction.status?.uppercased() ?? ""
        // Cancelled, rejected or only scheduled: no money moved (yet).
        if ["CNCL", "RJCT", "SCHD"].contains(status) { return nil }
        // Pending or reserved: shown right away, replaced once it's booked.
        self.isPending = ["PDNG", "PEND", "PENDING", "HOLD"].contains(status)
        self.mcc = (transaction.merchantCategoryCode ?? "").filter(\.isNumber)
        guard let money = transaction.transactionAmount else { return nil }
        let dateText = transaction.bookingDate ?? transaction.valueDate ?? transaction.transactionDate ?? ""
        let date: Date
        if isPending {
            // The day you paid, if the bank says so. A pending payment without any date is one you
            // just made: leaving it out would make it look like the payment never happened.
            let today = BankDates.parseDay(BankDates.dayString(.now)) ?? .now
            let paidOn = BankDates.parseDay(transaction.transactionDate ?? "") ?? BankDates.parseDay(dateText)
            date = min(paidOn ?? today, today)
        } else {
            guard let booked = BankDates.parseDay(dateText) else { return nil }
            date = booked
        }

        let indicator = transaction.creditDebitIndicator?.uppercased() ?? ""
        let isDebit = indicator.isEmpty ? money.amount < 0 : indicator == "DBIT"
        let remittance = (transaction.remittanceInformation ?? []).joined(separator: " ")
        let partyName = isDebit ? transaction.creditor?.name : transaction.debtor?.name
        let cleanedParty = (partyName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

        self.date = date
        self.amount = abs(money.amount)
        self.isDebit = isDebit
        self.counterparty = cleanedParty.isEmpty ? MerchantKey.displayName(fromDescription: remittance) : cleanedParty
        self.details = remittance
        self.counterpartyIBAN = ((isDebit ? transaction.creditorAccount?.iban : transaction.debtorAccount?.iban) ?? "")
            .replacingOccurrences(of: " ", with: "")
            .uppercased()
        self.accountName = account.displayName
        self.currency = money.currency ?? account.currency

        if let id = transaction.transactionId, !id.isEmpty {
            self.id = id
        } else if let reference = transaction.entryReference, !reference.isEmpty {
            self.id = reference
        } else {
            self.id = "\(account.uid)|\(dateText)|\(money.legacyAmount)|\(cleanedParty)|\(remittance.prefix(40))"
        }
    }
}

// MARK: - Recognizing the same merchant

enum MerchantKey {
    private static let phrases = ["apple pay", "google pay", "betaalpas", "contactless"]
    private static let stopWords: Set<String> = [
        "bea", "gea", "pas", "nr", "sepa", "incasso", "ideal", "overboeking", "periodieke", "doorlopende",
        "machtiging", "card", "payment", "to", "from", "naar", "van", "eur", "bv", "nv", "the", "de", "het",
        "transaction", "purchase", "ccv", "via", "kenmerk", "omschrijving", "iban", "bic", "naam", "id",
    ]

    /// Lowercase key of the first three meaningful words, e.g. "Vattenfall Klantenservice N.V." → "vattenfall klantenservice".
    static func make(_ text: String) -> String {
        let key = tokens(text).prefix(3).joined(separator: " ")
        // Payments without a name aren't all from the same shop.
        return key == namelessKey && text.hasPrefix(namelessTitle) ? "" : key
    }

    /// How a payment is called when the bank gives no name at all.
    static let namelessTitle = "Bank transaction"
    /// What `namelessTitle` was turned into before 1.20.3, as if it were one shop. It can still be
    /// linked to a fixed cost, which then swallowed every payment without a name.
    static let namelessKey = "bank"

    static func tokens(_ text: String) -> [String] {
        var lower = text.lowercased()
        for phrase in phrases {
            lower = lower.replacingOccurrences(of: phrase, with: " ")
        }
        let letters = String(lower.map { $0.isLetter ? $0 : " " })
        return letters
            .split(separator: " ")
            .map(String.init)
            .filter { $0.count > 1 && !stopWords.contains($0) }
    }

    /// A readable name from a payment description when there's no counterparty name.
    static func displayName(fromDescription text: String) -> String {
        let words = tokens(text).prefix(4).map { $0.prefix(1).uppercased() + $0.dropFirst() }
        let name = words.joined(separator: " ")
        return name.isEmpty ? namelessTitle : name
    }
}

// MARK: - Recurring payments → fixed cost suggestions

struct RecurringSuggestion: Identifiable {
    let id: String
    /// Merchant key (shared by payments with the same name).
    let merchantKey: String
    var name: String
    let amount: Decimal
    let frequency: CostFrequency
    let count: Int
    let lastDate: Date
    let amountVaries: Bool
}

/// One merchant you paid, for picking fixed costs by hand.
struct MerchantSummary: Identifiable {
    let id: String
    let name: String
    let lastAmount: Decimal
    let count: Int
    let lastDate: Date
}

enum RecurringDetector {
    /// Recurring payments (or, with `incoming: true`, recurring income such as salary and allowances).
    static func detect(_ transactions: [FetchedTransaction], ownIBANs: Set<String>,
                       now: Date = .now, incoming: Bool = false) -> [RecurringSuggestion] {
        let calendar = Calendar.current
        let relevant = transactions.filter { $0.isDebit != incoming && !ownIBANs.contains($0.counterpartyIBAN) }
        let groups = Dictionary(grouping: relevant) { $0.merchantKey }

        var suggestions: [RecurringSuggestion] = []
        for (merchant, merchantItems) in groups where !merchant.isEmpty && merchantItems.count >= 2 {
            // One payee can collect several different things (e.g. a bank: mortgage, account fee,
            // insurance). Treat each group of similar amounts separately.
            let clusters = amountClusters(merchantItems).filter { $0.count >= 2 }
            for (clusterIndex, items) in clusters.enumerated() {
            let key = clusters.count > 1 ? "\(merchant)~\(clusterIndex + 1)" : merchant
            let hint = clusters.count > 1 ? nameHint(for: items) : ""
            let sorted = items.sorted { $0.date < $1.date }

            // How many payments to this name are there in a typical month?
            let byMonth = Dictionary(grouping: sorted) { calendar.dateComponents([.year, .month], from: $0.date) }
            let perMonth = Int(median(byMonth.values.map { Double($0.count) }).rounded())

            if let whole = classify(sorted, now: now), whole.frequency == .weekly || perMonth < 2 {
                suggestions.append(suggestion(id: key, key: merchant, items: sorted, result: whole, suffix: hint))
                continue
            }

            // Several payments with the same name each month (e.g. a mortgage in two parts):
            // split them by size into separate series. Frequent shops (4+ a month) are skipped.
            guard (2...3).contains(perMonth) else { continue }
            var series: [[FetchedTransaction]] = Array(repeating: [], count: perMonth)
            for monthItems in byMonth.values {
                let bySize = monthItems.sorted { $0.amount > $1.amount }
                for (index, item) in bySize.enumerated() {
                    series[min(index, perMonth - 1)].append(item)
                }
            }
            for (index, part) in series.enumerated() where part.count >= 2 {
                let partSorted = part.sorted { $0.date < $1.date }
                guard let result = classify(partSorted, now: now), result.spread <= 0.25 else { continue }
                suggestions.append(suggestion(id: "\(key)#\(index + 1)", key: merchant, items: partSorted,
                                              result: result, suffix: hint + " (\(index + 1))"))
            }
            }
        }
        return suggestions.sorted { $0.amount > $1.amount }
    }

    /// Groups payments by similar amount (a new group starts at a jump of more than 25% or €5).
    static func amountClusters(_ items: [FetchedTransaction]) -> [[FetchedTransaction]] {
        var clusters: [[FetchedTransaction]] = []
        for item in items.sorted(by: { $0.amount < $1.amount }) {
            if let last = clusters.last, let previous = last.last {
                let mean = last.reduce(0) { $0 + $1.amount } / Decimal(last.count)
                if item.amount - previous.amount <= max(5, mean / 4) {
                    clusters[clusters.count - 1].append(item)
                    continue
                }
            }
            clusters.append([item])
        }
        return clusters
    }

    /// A few words from the payment description that aren't in the payee's name, e.g. " – Hypotheek Leningdeel".
    static func nameHint(for items: [FetchedTransaction]) -> String {
        guard let first = items.first else { return "" }
        let nameWords = Set(MerchantKey.tokens(first.counterparty))
        let descriptions = Dictionary(grouping: items.map(\.details)) { $0 }.mapValues(\.count)
        let common = descriptions.max { $0.value < $1.value }?.key ?? ""
        let words = MerchantKey.tokens(common)
            .filter { !nameWords.contains($0) && $0.count > 2 }
            .prefix(3)
            .map { $0.prefix(1).uppercased() + $0.dropFirst() }
        return words.isEmpty ? "" : " – " + words.joined(separator: " ")
    }

    private struct Classification {
        let frequency: CostFrequency
        let amount: Decimal
        let spread: Double
    }

    private static func classify(_ sorted: [FetchedTransaction], now: Date) -> Classification? {
        let calendar = Calendar.current
        var intervals: [Double] = []
        for index in 1..<sorted.count {
            let days = calendar.dateComponents([.day], from: sorted[index - 1].date, to: sorted[index].date).day ?? 0
            if days > 0 { intervals.append(Double(days)) }
        }
        guard !intervals.isEmpty else { return nil }
        let interval = median(intervals)

        let amounts = sorted.map(\.amount.double)
        let typical = median(amounts)
        guard typical > 0 else { return nil }
        let spread = ((amounts.max() ?? typical) - (amounts.min() ?? typical)) / typical

        guard let last = sorted.last else { return nil }
        let daysSinceLast = calendar.dateComponents([.day], from: last.date, to: now).day ?? 0

        // Weekly payments charged in batches, e.g. 2 × €8,99 on the same day every two weeks
        // (or 3 × after three weeks): the number of payments matches the number of weeks.
        let byDay = Dictionary(grouping: sorted) { calendar.startOfDay(for: $0.date) }
        if byDay.count >= 2, byDay.values.contains(where: { $0.count >= 2 }), spread <= 0.05,
           let firstDay = byDay.keys.min(), let lastDay = byDay.keys.max() {
            let span = calendar.dateComponents([.day], from: firstDay, to: lastDay).day ?? 0
            let paymentsBeforeLast = sorted.count - (byDay[lastDay]?.count ?? 0)
            let weeks = Double(span) / 7
            if span >= 14 && abs(Double(paymentsBeforeLast) - weeks) <= max(1, weeks * 0.2) && daysSinceLast <= 28 {
                return Classification(frequency: .weekly, amount: Decimal(money: typical), spread: spread)
            }
        }

        let frequency: CostFrequency
        if (6...8).contains(interval) && sorted.count >= 3 {
            frequency = .weekly
        } else if (6...8).contains(interval) && sorted.count == 2 && spread <= 0.05 && daysSinceLast <= 14 {
            // A weekly payment that has only happened twice so far: same amount, one week apart, recent.
            frequency = .weekly
        } else if (25...35).contains(interval) {
            // Allow the odd skipped month (an interval of about two months).
            let regular = intervals.filter { (20...40).contains($0) || (50...70).contains($0) }.count
            guard Double(regular) >= 0.7 * Double(intervals.count) else { return nil }
            frequency = .monthly
        } else if (85...95).contains(interval) {
            frequency = .quarterly
        } else {
            return nil
        }

        // Still active: the last payment isn't much longer ago than the usual interval.
        guard Double(daysSinceLast) <= interval * 1.5 + 10 else { return nil }

        return Classification(frequency: frequency, amount: Decimal(money: typical), spread: spread)
    }

    private static func suggestion(id: String, key: String, items: [FetchedTransaction],
                                   result: Classification, suffix: String) -> RecurringSuggestion {
        RecurringSuggestion(id: id,
                            merchantKey: key,
                            name: mostCommonName(in: items) + suffix,
                            amount: result.amount,
                            frequency: result.frequency,
                            count: items.count,
                            lastDate: items.last?.date ?? .now,
                            amountVaries: result.spread > 0.15)
    }

    /// Every merchant you paid, most recent first (for adding a fixed cost by hand).
    static func merchants(_ transactions: [FetchedTransaction], ownIBANs: Set<String>) -> [MerchantSummary] {
        let debits = transactions.filter { $0.isDebit && !ownIBANs.contains($0.counterpartyIBAN) }
        let groups = Dictionary(grouping: debits) { $0.merchantKey.isEmpty ? $0.counterparty : $0.merchantKey }

        var result: [MerchantSummary] = []
        for (key, items) in groups {
            // Amounts that come back (2× or more) get their own line, e.g. a mortgage and an account fee
            // from the same bank. The remaining one-off amounts stay together on one line.
            let clusters = amountClusters(items)
            let repeated = clusters.filter { $0.count >= 2 }
            let oneOffs = clusters.filter { $0.count < 2 }.flatMap { $0 }
            var parts: [[FetchedTransaction]] = repeated
            if !oneOffs.isEmpty { parts.append(oneOffs) }
            let splitNames = repeated.count > 1 || (repeated.count == 1 && !oneOffs.isEmpty)

            for (index, part) in parts.enumerated() {
                guard let last = part.max(by: { $0.date < $1.date }) else { continue }
                let isRepeated = index < repeated.count
                let name = mostCommonName(in: part) + (splitNames && isRepeated ? nameHint(for: part) : "")
                result.append(MerchantSummary(id: "\(key)~\(index)",
                                              name: name,
                                              lastAmount: isRepeated ? Decimal(money: median(part.map(\.amount.double))) : last.amount,
                                              count: part.count,
                                              lastDate: last.date))
            }
        }
        return result.sorted { $0.lastDate > $1.lastDate }
    }

    static func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        guard !sorted.isEmpty else { return 0 }
        let middle = sorted.count / 2
        return sorted.count % 2 == 0 ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[middle]
    }

    private static func mostCommonName(in items: [FetchedTransaction]) -> String {
        let counts = Dictionary(grouping: items.map(\.counterparty)) { $0 }.mapValues(\.count)
        return counts.max { $0.value < $1.value }?.key ?? items.first?.counterparty ?? L("Fixed cost")
    }
}

// MARK: - Connecting banks and fetching transactions

@MainActor
enum BankLink {
    private static let stateKey = "bankPendingState"
    private static let nameKey = "bankPendingName"
    private static let countryKey = "bankPendingCountry"
    private static let validUntilKey = "bankPendingValidUntil"

    /// Starts a bank login. Returns the URL to open in Safari.
    static func start(bank: ASPSP) async throws -> URL {
        let client = try EnableBankingClient.fromSettings()
        let state = UUID().uuidString
        let maxSeconds = Double(bank.maximumConsentValidity ?? 90 * 86_400)
        let seconds = max(min(maxSeconds, 180 * 86_400) - 3_600, 86_400)
        let validUntil = Date.now.addingTimeInterval(seconds)

        let defaults = UserDefaults.standard
        defaults.set(state, forKey: stateKey)
        defaults.set(bank.name, forKey: nameKey)
        defaults.set(bank.country, forKey: countryKey)
        defaults.set(validUntil.timeIntervalSince1970, forKey: validUntilKey)

        return try await client.startAuthorization(bank: bank, state: state,
                                                   redirectURL: BankSettings.redirectURL, validUntil: validUntil)
    }

    static func isCallback(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "budgetapp" && url.host?.lowercased() == "bank-callback"
    }

    /// Finishes the bank login after the redirect back into the app. Returns a message for the user.
    /// The bank you're logging in at (between choosing it and coming back).
    static var pendingBankName: String? {
        UserDefaults.standard.string(forKey: nameKey)
    }

    /// Saves the connection the bank approved, with its accounts.
    static func handleCallback(_ url: URL, context: ModelContext) async throws -> BankConnection {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? {
            items.first { $0.name == name }?.value
        }

        if let error = value("error") {
            throw BankError.noCode(value("error_description") ?? error)
        }
        guard let code = value("code"), !code.isEmpty else {
            throw BankError.noCode(L("no authorization code was received."))
        }

        let defaults = UserDefaults.standard
        if let expected = defaults.string(forKey: stateKey), let received = value("state"), expected != received {
            throw BankError.stateMismatch
        }

        let client = try EnableBankingClient.fromSettings()
        let session = try await client.createSession(code: code)

        let pendingValidUntil = Date(timeIntervalSince1970: defaults.double(forKey: validUntilKey))
        let validUntil = session.access?.validUntil.flatMap(BankDates.parseISO) ?? pendingValidUntil
        let bankName = defaults.string(forKey: nameKey) ?? L("Bank")
        let connection = BankConnection(sessionID: session.sessionId,
                                        bankName: bankName,
                                        bankCountry: defaults.string(forKey: countryKey) ?? "",
                                        validUntil: validUntil)
        context.insert(connection)

        var count = 0
        for account in session.accounts ?? [] {
            guard let uid = account.uid, !uid.isEmpty else { continue }
            let link = BankAccountLink(uid: uid,
                                       iban: account.accountId?.iban ?? "",
                                       name: account.name ?? "",
                                       currency: account.currency ?? "")
            context.insert(link)
            link.connection = connection
            count += 1
        }
        context.saveOrReport()

        defaults.removeObject(forKey: stateKey)
        defaults.removeObject(forKey: nameKey)
        defaults.removeObject(forKey: countryKey)
        defaults.removeObject(forKey: validUntilKey)

        _ = count
        return connection
    }

    /// A payment without an ID of the bank gets one that starts with the account's ID, and that one
    /// is new every time you connect the bank again. This gives such a payment the ID it already has
    /// in Budget, so connecting again doesn't add everything a second time.
    private static func keepingKnownIDs(_ transactions: [FetchedTransaction], context: ModelContext) -> [FetchedTransaction] {
        let accounts = Set(((try? context.fetch(FetchDescriptor<BankAccountLink>())) ?? []).map(\.uid))
        guard transactions.contains(where: { tail(of: $0.id, accounts: accounts, known: true) != nil }) else { return transactions }
        let expenses = (try? context.fetch(FetchDescriptor<Expense>())) ?? []
        var stored = expenses.map { $0.pendingInfo?.id ?? $0.externalID }
        stored += BankSync.dismissedValues
        stored += ((try? context.fetch(FetchDescriptor<PlannedPayment>())) ?? []).map(\.externalID)
        stored += ((try? context.fetch(FetchDescriptor<CashWithdrawal>())) ?? []).map(\.externalID)
        stored += ((try? context.fetch(FetchDescriptor<IncomingPayment>())) ?? []).map(\.externalID)
        stored += FixedCostMatcher.recordedPaymentIDs(context: context)
        stored += SpendingHistory.shared.payments.map(\.id)
        return keepingKnownIDs(transactions, accounts: accounts, stored: stored)
    }

    nonisolated static func keepingKnownIDs(_ transactions: [FetchedTransaction], accounts: Set<String>,
                                            stored: [String]) -> [FetchedTransaction] {
        var old: [String: String] = [:]
        for id in stored {
            if let rest = tail(of: id, accounts: accounts, known: false) { old[rest] = id }
        }
        guard !old.isEmpty else { return transactions }
        return transactions.map { item in
            tail(of: item.id, accounts: accounts, known: true).flatMap { old[$0] }.map { item.with(id: $0) } ?? item
        }
    }

    /// The part after the account ("|2026-12-24|3.27|…"), for an ID made by Budget. `known`: whether
    /// the account has to be one that's connected now, or one that isn't any more.
    nonisolated private static func tail(of id: String, accounts: Set<String>, known: Bool) -> String? {
        guard !id.hasPrefix("fp|"), !id.hasPrefix(Expense.pendingPrefix), let bar = id.firstIndex(of: "|"),
              id[bar...].filter({ $0 == "|" }).count >= 4,
              accounts.contains(String(id[..<bar])) == known else { return nil }
        return String(id[bar...])
    }

    /// Two coffees of the same price on one day, from a bank that gives no ID and no name, look
    /// exactly the same. The second one gets its own ID, so it isn't taken for the first.
    /// Only for one account's payments, straight from the bank.
    nonisolated static func numbered(_ transactions: [FetchedTransaction]) -> [FetchedTransaction] {
        var counts: [String: Int] = [:]
        return transactions.map { item in
            guard item.isNameless, item.id.contains("|") else { return item }
            let count = counts[(item.isPending ? "p" : "b") + item.id, default: 0] + 1
            counts[(item.isPending ? "p" : "b") + item.id] = count
            return count == 1 ? item : item.with(id: item.id + "|#\(count)")
        }
    }

    /// Transactions from all active connections since `from`, plus the IBANs of your own accounts.
    /// Booked transactions since `from`; with `includePending`, also ones the bank hasn't booked yet.
    static func fetchTransactions(context: ModelContext, from: Date, includePending: Bool = false,
                                  longest: Bool = false,
                                  onProgress: ((BankFetchEvent) -> Void)? = nil) async throws
        -> (transactions: [FetchedTransaction], ownIBANs: Set<String>, failedAccounts: Int) {
        let connections = ((try? context.fetch(FetchDescriptor<BankConnection>())) ?? []).filter(\.isValid)
        guard !connections.isEmpty else { throw BankError.noConnections }

        let client = try EnableBankingClient.fromSettings()
        var result: [FetchedTransaction] = []
        var ownIBANs: Set<String> = []

        for connection in connections {
            for account in connection.accounts ?? [] {
                let iban = account.iban.replacingOccurrences(of: " ", with: "").uppercased()
                if !iban.isEmpty { ownIBANs.insert(iban) }
            }
        }

        // One account failing (e.g. a bank's rate limit) shouldn't stop the others.
        var failed = 0
        var succeeded = 0
        var firstError: Error?
        for connection in connections {
            var connectionError: Error?
            let accounts = (connection.accounts ?? []).filter(\.isEnabled)
            let countBefore = result.count
            for (index, account) in accounts.enumerated() {
                onProgress?(.account(bankID: connection.sessionID, name: account.displayName,
                                     index: index + 1, count: accounts.count))
                do {
                    let raw = try await client.transactions(accountUID: account.uid, from: from, longest: longest)
                    result.append(contentsOf: numbered(raw.compactMap { FetchedTransaction($0, account: account) })
                        .filter { includePending || !$0.isPending })
                    succeeded += 1
                } catch {
                    failed += 1
                    connectionError = connectionError ?? error
                    firstError = firstError ?? error
                }
            }
            if connectionError == nil {
                connection.lastSyncedAt = .now
            }
            onProgress?(.bank(bankID: connection.sessionID, payments: result.count - countBefore, error: connectionError))
        }
        context.saveOrReport()
        if succeeded == 0, let firstError {
            throw firstError
        }

        // The same transaction can show up twice (e.g. on both sides of an own transfer); keep one per ID.
        // The booked one wins from a pending one with the same ID.
        var seen: Set<String> = []
        let unique = (result.filter { !$0.isPending } + result.filter(\.isPending)).filter { seen.insert($0.id).inserted }
        let known = keepingKnownIDs(unique, context: context)
        let home = ExchangeRates.home(context: context)
        let foreign = Set(known.map { $0.currency.uppercased() }).filter { $0.count == 3 && $0 != "XXX" && $0 != home }
        guard !foreign.isEmpty else { return (known.sorted { $0.date > $1.date }, ownIBANs, failed) }
        let table = await ExchangeRates.load(foreign, to: home, from: known.map(\.date).min() ?? from)
        let converted = ExchangeRates.inHomeCurrency(known, home: home, table: table)
        return (converted.sorted { $0.date > $1.date }, ownIBANs, failed)
    }
}
