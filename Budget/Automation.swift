import Foundation
import SwiftData
import UserNotifications

// MARK: - Automatic bank sync

@MainActor
enum BankSync {
    static let autoSyncKey = "bankAutoSync"
    static let backgroundKey = "bankBackgroundSync"
    private static let lastSyncKey = "bankLastAutoSync"
    private static let dismissedKey = "bankDismissedTransactionIDs"
    private static let lastMonitorKey = "fixedCostMonitorLastRun"

    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: autoSyncKey) as? Bool ?? true
    }

    /// Whether your iPhone may sync the bank while Budget is closed.
    static func syncsInBackground(context: ModelContext) -> Bool {
        isEnabled && (UserDefaults.standard.object(forKey: backgroundKey) as? Bool ?? true) && canSync(context: context)
    }

    /// One sync at a time (opening the app can ask twice).
    private static var isSyncing = false

    static var lastSync: Date? {
        let value = UserDefaults.standard.double(forKey: lastSyncKey)
        return value > 0 ? Date(timeIntervalSince1970: value) : nil
    }

    /// Remembers a transaction you removed, so it isn't added again.
    static func dismiss(externalID: String) {
        guard !externalID.isEmpty else { return }
        remember([externalID])
    }

    /// Remembers a bank payment you removed, by its bank ID and by day, amount and payee
    /// (in case the bank gives the same payment a different ID later), so it isn't imported again.
    static func dismiss(_ expense: Expense) {
        guard expense.source == "bank" else { return }
        var values = [fingerprint(date: expense.date, amount: expense.money, name: expense.note)]
        if let info = expense.pendingInfo, expense.isFromGap {
            BalanceGaps.shared.dismiss(pendingID: info.id)
            return
        }
        if let info = expense.pendingInfo {
            // Also by its bank ID, so it isn't added again while it's still pending.
            values.append(Expense.pendingPrefix + info.id)
            // The booked payment usually comes a few days later: don't add that one either.
            for offset in 1...5 {
                if let later = Calendar.current.date(byAdding: .day, value: offset, to: expense.date) {
                    values.append(fingerprint(date: later, amount: expense.money, name: expense.note))
                }
            }
        }
        if !expense.externalID.isEmpty {
            values.append(expense.externalID)
        }
        remember(values)
    }

    static func fingerprint(date: Date, amount: Decimal, name: String) -> String {
        let day = Calendar.current.dateComponents([.year, .month, .day], from: date)
        let cents = NSDecimalNumber(decimal: (amount * 100).rounded(scale: 0)).intValue
        let key = MerchantKey.make(name)
        return "fp|\(day.year ?? 0)-\(day.month ?? 0)-\(day.day ?? 0)|\(cents)|"
            + (key.isEmpty ? MerchantKey.namelessKey : key)
    }

    static func fingerprint(of transaction: FetchedTransaction) -> String {
        fingerprint(date: transaction.date, amount: transaction.amount, name: transaction.counterparty)
    }

    /// IDs and fingerprints of bank payments you removed.
    static var dismissedValues: Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: dismissedKey) ?? [])
    }

    /// Lets a bank payment in again that was left out by mistake.
    static func forget(ids: Set<String>) {
        let values = UserDefaults.standard.stringArray(forKey: dismissedKey) ?? []
        UserDefaults.standard.set(values.filter { !ids.contains($0) }, forKey: dismissedKey)
    }

    private static func remember(_ values: [String]) {
        var ids = UserDefaults.standard.stringArray(forKey: dismissedKey) ?? []
        ids.append(contentsOf: values)
        UserDefaults.standard.set(Array(ids.suffix(4000)), forKey: dismissedKey)
    }

    /// You asked for it (pulled down): syncs with the whole app covered by what's happening (see
    /// `SyncCover`). Doesn't wait for it, so the pull-down spinner goes away. When the app is
    /// already syncing by itself, that sync is shown instead of starting a second one.
    static func syncNow(context: ModelContext) {
        guard canSync(context: context) else { return }
        SyncProgress.shared.cover()
        guard !isSyncing else { return }
        // Its own task: the one of a pull-down is cancelled when the list changes.
        Task {
            await syncIfNeeded(context: context, force: true)
            IncomingPayments.releaseOrphans(context: context)
        }
    }

    private static func validConnections(context: ModelContext) -> [BankConnection] {
        ((try? context.fetch(FetchDescriptor<BankConnection>())) ?? []).filter(\.isValid)
    }

    private static func canSync(context: ModelContext) -> Bool {
        !validConnections(context: context).isEmpty && !BankSettings.appID.isEmpty && BankSettings.hasPrivateKey
    }

    /// Fetches new bank transactions and adds them as expenses to check.
    /// Runs every time you open the app (at most once a minute), telling the banks you're using it.
    /// If that can't be told, it's a background fetch: at most once an hour, because many banks
    /// allow only about four of those a day. `force` skips the waiting. `background`: while the app
    /// is closed, at most once every six hours and without the weekly extras. Returns how many were added.
    @discardableResult
    static func syncIfNeeded(context: ModelContext, force: Bool = false, background: Bool = false) async -> Int {
        guard force || isEnabled else { return 0 }
        guard canSync(context: context), !isSyncing else { return 0 }
        isSyncing = true
        defer { isSyncing = false }
        let progress = SyncProgress.shared
        let banks = validConnections(context: context).map { (id: $0.sessionID, name: $0.bankName) }
        let checksFixedCosts = !background && isMonitorDue && Notifications.isEnabled(.fixedCostChanges)
        if force {
            progress.start(banks: banks, checksFixedCosts: checksFixedCosts)
        }
        if background {
            BankPresence.headers = [:]
        } else {
            await BankPresence.prepare()
        }
        let wait: TimeInterval = background ? 6 * 3600 : (BankPresence.isPresent ? 60 : 3600)
        // Covered now = you pulled down in the meantime, so don't skip it.
        if !force, !progress.isCovering, let last = lastSync, Date.now.timeIntervalSince(last) < wait { return 0 }

        let periods = (try? context.fetch(FetchDescriptor<BudgetPeriod>(sortBy: [SortDescriptor(\.startDate)]))) ?? []
        let periodStart = periods.last(where: { $0.isCurrent })?.startDate
            ?? Calendar.current.date(byAdding: .day, value: -30, to: .now) ?? .now
        var from = periodStart
        if let last = lastSync, let overlap = Calendar.current.date(byAdding: .day, value: -3, to: last), overlap < from {
            from = overlap
        }
        // About once a week, look further back to learn which payments are fixed costs.
        let shouldLearn = !background && FixedCostMatcher.needsLearning
        let fetchFrom = shouldLearn ? min(from, FixedCostMatcher.learningStart) : from

        if !force {
            progress.start(banks: banks, checksFixedCosts: checksFixedCosts)
        }
        progress.complete(SyncProgress.prepareID,
                          detail: L("Getting payments since ") + fetchFrom.formatted(.dateTime.day().month(.wide)))

        do {
            let all = try await BankLink.fetchTransactions(context: context, from: fetchFrom, includePending: true,
                                                           onProgress: { progress.follow($0) })
            progress.begin(SyncProgress.sortID, detail: L("Finding categories and fixed costs"))
            // A moment to show that: the sorting itself keeps the screen busy.
            try? await Task.sleep(for: .milliseconds(80))
            // Everything below works with booked payments; pending ones are handled at the end.
            let fetched = (transactions: all.transactions.filter { !$0.isPending }, ownIBANs: all.ownIBANs)
            let pending = all.transactions.filter(\.isPending)
            SpendingHistory.shared.merge(fetched.transactions, ownIBANs: fetched.ownIBANs, from: fetchFrom)
            if shouldLearn {
                FixedCostMatcher.learn(from: fetched, context: context)
            }
            let plannedIDs = PlannedMatcher.match(fetched.transactions, context: context)
            FixedCostMatcher.releaseNameless(fetched.transactions, plannedIDs: plannedIDs, context: context)
            FixedCostMatcher.recordPayments(fetched.transactions, context: context)
            let withdrawalIDs = CashWallet.recordWithdrawals(fetched.transactions, context: context)
            CashWallet.removeImportedWithdrawals(ids: withdrawalIDs, context: context)
            let startOfFrom = Calendar.current.startOfDay(for: from)
            let recent = fetched.transactions.filter {
                $0.date >= startOfFrom && !plannedIDs.contains($0.id) && !withdrawalIDs.contains($0.id)
            }
            ExchangeRates.repair(with: all.transactions.filter { $0.date >= startOfFrom }, context: context)
            // Pending expenses that are booked now take over their booked payment first,
            // so it isn't added a second time below.
            PendingPayments.reconcile(pending: pending, booked: recent,
                                      allAccountsFetched: all.failedAccounts == 0, context: context)
            Saving.record(recent, context: context)
            var added = addForReview(recent, ownIBANs: fetched.ownIBANs, context: context)
            added += IncomingPayments.record(recent, ownIBANs: fetched.ownIBANs, history: fetched.transactions,
                                             context: context)
            let newPending = PendingPayments.newCandidates(pending: pending, booked: recent, context: context)
            added += addForReview(newPending, ownIBANs: fetched.ownIBANs, context: context, pending: true)
            FixedCostMatcher.removeUncheckedFixedCosts(context: context)
            PlannedMatcher.absorbImportedExpenses(context: context)
            BankReport.shared.update(transactions: all.transactions.filter { $0.date >= startOfFrom },
                                     ownIBANs: fetched.ownIBANs, plannedIDs: plannedIDs,
                                     withdrawalIDs: withdrawalIDs, context: context)
            UserDefaults.standard.set(Date.now.timeIntervalSince1970, forKey: lastSyncKey)
            progress.complete(SyncProgress.sortID, detail: added == 0 ? L("Nothing new") : SyncProgress.countText(added))

            progress.begin(SyncProgress.balanceID)
            if await Money.refreshBankBalance(context: context) {
                progress.complete(SyncProgress.balanceID)
                if all.failedAccounts == 0 {
                    let accounts = validConnections(context: context).flatMap { $0.accounts ?? [] }.filter(\.isEnabled)
                    let refreshed = Money.refreshed
                    BalanceGaps.shared.update(accounts: accounts, transactions: fetched.transactions, from: fetchFrom,
                                              balances: Money.accountBalances.filter { refreshed.contains($0.key) },
                                              home: ExchangeRates.home(context: context), context: context)
                }
            } else {
                progress.fail(SyncProgress.balanceID, detail: L("The bank didn't give the balance this time."))
            }
            Notifications.checkBudgets(context: context)
            AccountCheck.notify(context: context)
            progress.begin(SyncProgress.fixedCostsID, detail: L("Looking for changed prices, once a week"))
            if !background {
                await runWeeklyMonitorIfDue(context: context)
            }
            progress.complete(SyncProgress.fixedCostsID)
            progress.finish(added: added)
            return added
        } catch {
            progress.stop(error)
            return 0
        }
    }

    /// Gets the bank payments of one period (also an older one) and adds the new ones to check,
    /// right in Transactions. Returns how many were added.
    static func importPeriod(start: Date, end: Date, context: ModelContext) async throws -> Int {
        let all = try await BankLink.fetchTransactions(context: context, from: start)
        let startOfDay = Calendar.current.startOfDay(for: start)
        let transactions = all.transactions.filter { !$0.isPending && $0.date >= startOfDay && $0.date < end }
        let plannedIDs = PlannedMatcher.match(transactions, context: context)
        FixedCostMatcher.recordPayments(transactions, context: context)
        let withdrawalIDs = CashWallet.recordWithdrawals(transactions, context: context)
        CashWallet.removeImportedWithdrawals(ids: withdrawalIDs, context: context)
        let rest = transactions.filter { !plannedIDs.contains($0.id) && !withdrawalIDs.contains($0.id) }
        PendingPayments.reconcile(pending: [], booked: rest, allAccountsFetched: false, context: context)
        var added = addForReview(rest, ownIBANs: all.ownIBANs, context: context)
        added += IncomingPayments.record(rest, ownIBANs: all.ownIBANs, history: all.transactions, context: context)
        FixedCostMatcher.removeUncheckedFixedCosts(context: context)
        PlannedMatcher.absorbImportedExpenses(context: context)
        return added
    }

    /// A payment you typed in yourself becomes the bank's payment once that comes in, so it isn't
    /// there twice. Same amount, from the day before you typed it to five days later; each one once.
    /// Your category, parts and text stay.
    static func takeOverManual(_ transaction: FetchedTransaction, from manual: inout [Expense],
                               pending: Bool) -> Bool {
        let calendar = Calendar.current
        let day = calendar.startOfDay(for: transaction.date)
        func distance(_ expense: Expense) -> Int {
            calendar.dateComponents([.day], from: calendar.startOfDay(for: expense.date), to: day).day ?? 99
        }
        let candidates = manual.indices.filter {
            manual[$0].money == transaction.amount && (-1...5).contains(distance(manual[$0]))
        }
        guard let index = candidates.min(by: { abs(distance(manual[$0])) < abs(distance(manual[$1])) }) else { return false }
        let expense = manual.remove(at: index)
        expense.externalID = pending ? Expense.pendingExternalID(for: transaction) : transaction.id
        expense.source = "bank"
        expense.accountName = transaction.accountName
        expense.namedByYou = transaction.isNameless
        if expense.note.isEmpty {
            expense.note = transaction.counterparty
        } else if !transaction.isNameless {
            // The payee goes on top, what you typed under it.
            if MerchantKey.make(expense.note) != transaction.merchantKey { expense.memo = expense.note }
            expense.note = transaction.counterparty
        }
        return true
    }

    static func addForReview(_ transactions: [FetchedTransaction], ownIBANs: Set<String>,
                             context: ModelContext, pending: Bool = false) -> Int {
        let expenses = (try? context.fetch(FetchDescriptor<Expense>())) ?? []
        let known = Set(expenses.map(\.externalID).filter { !$0.isEmpty })
            .union(UserDefaults.standard.stringArray(forKey: dismissedKey) ?? [])
        let knownPendingIDs = Set(expenses.compactMap { $0.pendingInfo?.id })
        let fixedKeys = FixedCostMatcher.fixedKeys(context: context)
        let categories = (try? context.fetch(FetchDescriptor<BudgetCategory>(sortBy: [SortDescriptor(\.sortOrder)]))) ?? []
        let rules = (try? context.fetch(FetchDescriptor<CategoryRule>())) ?? []

        var remembered: [String: BudgetCategory] = [:]
        for expense in expenses.sorted(by: { $0.date < $1.date }) where expense.source == "bank" && !expense.needsReview && !expense.hasParts {
            if let category = expense.category {
                remembered[MerchantKey.make(expense.note)] = category
            }
        }
        // Payments without a name say nothing about each other.
        remembered[""] = nil
        var names: [String: String] = [:]
        var amounts: [String: [Decimal]] = [:]
        for expense in expenses where expense.source == "bank" {
            let key = MerchantKey.make(expense.note)
            if !expense.shownName.isEmpty { names[key] = expense.shownName }
            if !expense.needsReview { amounts[key, default: []].append(expense.money) }
        }
        names[""] = nil
        amounts[""] = nil
        let subs = Subcategories.remembered(expenses)
        fillAccountNames(expenses, from: transactions)
        let fixedPaymentIDs = FixedCostMatcher.recordedPaymentIDs(context: context)
        var manual = expenses.filter { $0.source.isEmpty && $0.externalID.isEmpty && !$0.isCash && $0.money > 0 }

        var added = 0
        for transaction in transactions where transaction.isDebit {
            guard !known.contains(Expense.pendingPrefix + transaction.id),
                  !knownPendingIDs.contains(transaction.id),
                  !known.contains(transaction.id),
                  !known.contains(fingerprint(of: transaction)),
                  !ownIBANs.contains(transaction.counterpartyIBAN),
                  !fixedKeys.contains(transaction.merchantKey),
                  !(transaction.isNameless && fixedPaymentIDs.contains(transaction.id)) else { continue }
            if takeOverManual(transaction, from: &manual, pending: pending) { continue }
            let expense = Expense(amount: transaction.amount, date: transaction.date,
                                  note: transaction.counterparty, category: nil)
            expense.externalID = pending ? Expense.pendingExternalID(for: transaction) : transaction.id
            expense.source = "bank"
            let key = transaction.merchantKey
            let rule = AutoCategory.rule(for: transaction.categoryText, amount: transaction.amount, in: rules)
            // A shop you trust doesn't have to be checked, unless it's much more than usual.
            let isTrusted = rule?.isTrusted == true
                && !ShopTrust.isUnusual(transaction.amount, earlier: amounts[key] ?? [])
            expense.needsReview = !isTrusted
            expense.shownName = names[key] ?? ""
            expense.accountName = transaction.accountName
            expense.originalCurrency = transaction.originalCurrency
            expense.originalMoney = transaction.originalAmount
            context.insert(expense)
            expense.category = rule?.category ?? remembered[key]
                ?? AutoCategory.suggest(for: transaction.categoryText, mcc: transaction.mcc, amount: transaction.amount,
                                        in: categories, rules: rules)
            expense.subName = subs[key] ?? ""
            // Only what's left for you to do.
            if !isTrusted { added += 1 }
        }
        context.saveOrReport()
        return added
    }

    /// Payments from before the app kept which account they were paid from.
    static func fillAccountNames(_ expenses: [Expense], from transactions: [FetchedTransaction]) {
        let missing = expenses.filter { $0.source == "bank" && $0.accountName.isEmpty }
        guard !missing.isEmpty else { return }
        let accounts = Dictionary(transactions.map { ($0.id, $0.accountName) }, uniquingKeysWith: { first, _ in first })
        for expense in missing {
            expense.accountName = accounts[expense.externalID] ?? expense.pendingInfo?.account ?? ""
        }
    }

    private static var isMonitorDue: Bool {
        Date.now.timeIntervalSince1970 - UserDefaults.standard.double(forKey: lastMonitorKey) > 7 * 86_400
    }

    /// Once a week: look for fixed costs that changed price and new recurring payments.
    private static func runWeeklyMonitorIfDue(context: ModelContext) async {
        guard isMonitorDue else { return }
        UserDefaults.standard.set(Date.now.timeIntervalSince1970, forKey: lastMonitorKey)
        guard Notifications.isEnabled(.fixedCostChanges),
              let result = try? await FixedCostMonitor.check(context: context) else { return }
        let count = result.changes.count + result.newPayments.count
        guard count > 0 else { return }
        Notifications.send(id: "fixed-cost-monitor",
                           title: L("Your fixed costs changed"),
                           body: count == 1
                               ? L("1 fixed cost changed or is new. Open Budget to check it.")
                               : L("\(count) fixed costs changed or are new. Open Budget to check them."))
    }
}

// MARK: - Keeping fixed costs out of your expenses

/// Fixed costs are already deducted at the start of a period, so their bank payments
/// must not be imported as expenses as well.
@MainActor
enum FixedCostMatcher {
    private static let lastLearnKey = "fixedCostMatcherLastLearnV2"
    /// Merchants you said to always skip, without linking them to a fixed cost.
    private static let skippedKey = "bankSkippedMerchantKeys"

    static var learningStart: Date {
        Calendar.current.date(byAdding: .day, value: -185, to: .now) ?? .now
    }

    /// Look again at the next sync, e.g. after you changed your fixed costs.
    static func requestLearning() {
        UserDefaults.standard.removeObject(forKey: lastLearnKey)
    }

    static var needsLearning: Bool {
        Date.now.timeIntervalSince1970 - UserDefaults.standard.double(forKey: lastLearnKey) > 7 * 86_400
    }

    /// Merchant keys of all payments that belong to a fixed cost.
    static func fixedKeys(context: ModelContext) -> Set<String> {
        let templates = (try? context.fetch(FetchDescriptor<FixedCostTemplate>())) ?? []
        var keys = Set(templates.map { MerchantKey.make($0.name) })
        for template in templates {
            keys.formUnion(template.bankKeyList)
        }
        // Money that goes to a savings goal isn't spending either.
        for goal in (try? context.fetch(FetchDescriptor<SavingsGoal>())) ?? [] {
            keys.formUnion(goal.transferKeyList)
        }
        keys.formUnion(UserDefaults.standard.stringArray(forKey: skippedKey) ?? [])
        keys.remove("")
        keys.remove(MerchantKey.namelessKey)
        return keys
    }

    /// Bank payments already counted as a fixed cost.
    static func recordedPaymentIDs(context: ModelContext) -> Set<String> {
        let costs = (try? context.fetch(FetchDescriptor<PeriodFixedCost>())) ?? []
        return Set(costs.flatMap(\.bankPaymentIDList))
    }

    private static let namelessRepairedKey = "namelessPaymentsReleased"

    /// Once: before 1.20.3 all payments without a name counted as one shop. When one of them was a
    /// fixed cost, the others were skipped and counted as paid for that fixed cost. This lets them
    /// in again. Payments you deleted yourself stay away: those are also remembered by day and amount.
    static func releaseNameless(_ transactions: [FetchedTransaction], plannedIDs: Set<String>, context: ModelContext) {
        guard !UserDefaults.standard.bool(forKey: namelessRepairedKey) else { return }
        let nameless = transactions.filter { $0.isDebit && $0.isNameless && !plannedIDs.contains($0.id) }
        guard !nameless.isEmpty else { return }
        let dismissed = BankSync.dismissedValues
        BankSync.forget(ids: Set(nameless.filter { !dismissed.contains(BankSync.fingerprint(of: $0)) }.map(\.id)))
        let costs = (try? context.fetch(FetchDescriptor<PeriodFixedCost>())) ?? []
        for cost in costs where !cost.bankPaymentIDs.isEmpty {
            for item in nameless where item.amount != cost.money {
                cost.removePayment(id: item.id, amount: item.amount)
            }
        }
        context.saveOrReport()
        UserDefaults.standard.set(true, forKey: namelessRepairedKey)
    }

    /// The fixed cost a payment without a name is for: exactly its amount, around its usual date,
    /// not paid yet, and not one that's known to be paid from a bank that does give names.
    static func namelessMatch(_ transaction: FetchedTransaction, in period: BudgetPeriod,
                              templates: [FixedCostTemplate]) -> PeriodFixedCost? {
        let matches = (period.fixedCosts ?? []).filter { cost in
            guard cost.paidMoney == 0, !cost.markedPaid, cost.money == transaction.amount,
                  let template = templates.first(where: { $0.key == cost.templateKey }),
                  template.bankKeyList.isEmpty,
                  let due = FixedCostStatus.dueDate(of: template, in: period) else { return false }
            return abs(transaction.date.timeIntervalSince(due)) <= 5 * 86_400
        }
        return matches.count == 1 ? matches.first : nil
    }

    /// Links recurring bank payments to your fixed costs. A fixed cost you typed in yourself
    /// (so its name differs from the bank's) is linked when exactly one recurring payment
    /// has the same frequency and practically the same amount.
    static func learn(from fetched: (transactions: [FetchedTransaction], ownIBANs: Set<String>),
                      context: ModelContext) {
        let templates = (try? context.fetch(FetchDescriptor<FixedCostTemplate>())) ?? []
        let suggestions = RecurringDetector.detect(fetched.transactions, ownIBANs: fetched.ownIBANs)
            .filter { !$0.amountVaries }
        let suggestionKeys = Set(suggestions.map(\.merchantKey))
        // Payees that already belong to a fixed cost can't be linked to another one.
        var takenKeys: Set<String> = []
        for template in templates {
            takenKeys.formUnion(template.bankKeyList)
            takenKeys.insert(MerchantKey.make(template.name))
        }

        for template in templates {
            let ownKeys = Set(template.bankKeyList + [MerchantKey.make(template.name)])
            guard ownKeys.isDisjoint(with: suggestionKeys) else { continue }
            let tolerance = max(Decimal(string: "0.5")!, template.money * 2 / 100)
            let candidates = suggestions.filter {
                !takenKeys.contains($0.merchantKey)
                    && $0.frequency == template.frequency && abs($0.amount - template.money) <= tolerance
            }
            if candidates.count == 1, let match = candidates.first {
                template.addBankKey(match.merchantKey)
                takenKeys.insert(match.merchantKey)
            }
        }
        context.saveOrReport()
        UserDefaults.standard.set(Date.now.timeIntervalSince1970, forKey: lastLearnKey)
    }

    /// Marks a merchant as a fixed cost: future payments are skipped and
    /// expenses already imported from this merchant are removed.
    /// Pass `nil` to skip the merchant without linking it to a fixed cost.
    @discardableResult
    static func markAsFixedCost(merchantKey: String, template: FixedCostTemplate?, context: ModelContext) -> Int {
        guard !merchantKey.isEmpty else { return 0 }
        if let template {
            template.addBankKey(merchantKey)
        } else {
            var skipped = UserDefaults.standard.stringArray(forKey: skippedKey) ?? []
            if !skipped.contains(merchantKey) {
                skipped.append(merchantKey)
                UserDefaults.standard.set(skipped, forKey: skippedKey)
            }
        }
        let expenses = (try? context.fetch(FetchDescriptor<Expense>())) ?? []
        var removed = 0
        for expense in expenses where expense.source == "bank" && MerchantKey.make(expense.note) == merchantKey {
            BankSync.dismiss(externalID: expense.externalID)
            context.delete(expense)
            removed += 1
        }
        context.saveOrReport()
        return removed
    }

    /// A payment without a name: only this one is a fixed cost, not every payment without a name.
    static func markAsFixedCost(single expense: Expense, template: FixedCostTemplate?, context: ModelContext) {
        if let template {
            let periods = (try? context.fetch(FetchDescriptor<BudgetPeriod>())) ?? []
            let costs = periods.first { $0.contains(expense.date) }?.fixedCosts ?? []
            costs.first { $0.templateKey == template.key }?
                .recordPayment(id: expense.externalID, amount: expense.money)
        }
        BankSync.dismiss(expense)
        context.delete(expense)
        context.saveOrReport()
    }

    /// Notes which fixed costs have been paid in their period, from the bank payments.
    /// When several fixed costs share a payee (like your bank), the payment goes to the one
    /// whose remaining amount is closest.
    static func recordPayments(_ transactions: [FetchedTransaction], context: ModelContext) {
        let templates = (try? context.fetch(FetchDescriptor<FixedCostTemplate>())) ?? []
        guard !templates.isEmpty else { return }
        let periods = (try? context.fetch(FetchDescriptor<BudgetPeriod>())) ?? []
        var keysByTemplate: [String: Set<String>] = [:]
        for template in templates {
            var keys = Set(template.bankKeyList)
            keys.insert(MerchantKey.make(template.name))
            keys.remove("")
            keysByTemplate[template.key] = keys
        }

        var changed = false
        let knownIDs = Set(((try? context.fetch(FetchDescriptor<Expense>())) ?? []).map(\.externalID))
            .union(recordedPaymentIDs(context: context))
        for transaction in transactions where transaction.isDebit {
            if transaction.isNameless {
                // Only the amount and the day to go by.
                if !knownIDs.contains(transaction.id),
                   let period = periods.first(where: { $0.contains(transaction.date) }),
                   let cost = namelessMatch(transaction, in: period, templates: templates) {
                    cost.recordPayment(id: transaction.id, amount: transaction.amount)
                    changed = true
                }
                continue
            }
            let matchingKeys = templates.filter { keysByTemplate[$0.key]?.contains(transaction.merchantKey) ?? false }
                .map(\.key)
            guard !matchingKeys.isEmpty,
                  let period = periods.first(where: { $0.contains(transaction.date) }) else { continue }
            let costs = (period.fixedCosts ?? []).filter { matchingKeys.contains($0.templateKey) }
            guard !costs.contains(where: { $0.bankPaymentIDList.contains(transaction.id) }) else { continue }
            let best = costs.min { first, second in
                abs(first.money - first.paidMoney - transaction.amount)
                    < abs(second.money - second.paidMoney - transaction.amount)
            }
            guard let best else { continue }
            let isWhole = best.paidMoney == 0 && abs(transaction.amount - best.money) <= max(1, best.money / 4)
            best.recordPayment(id: transaction.id, amount: transaction.amount)
            changed = true
            // Its usual day follows the bank (a weekend later is still the same day).
            if isWhole, let template = templates.first(where: { $0.key == best.templateKey }), template.frequency == .monthly,
               transaction.date > .now.addingTimeInterval(-62 * 86_400) {
                let due = FixedCostStatus.dueDate(of: template, in: period)
                if due.map({ abs(transaction.date.timeIntervalSince($0)) > 4.5 * 86_400 }) ?? true {
                    template.anchorDate = transaction.date
                }
            }
        }
        if changed {
            context.saveOrReport()
        }
    }

    /// Bank expenses (checked or not) that belong to a fixed cost.
    static func importedFixedCosts(in expenses: [Expense], keys: Set<String>) -> [Expense] {
        expenses.filter { $0.source == "bank" && keys.contains(MerchantKey.make($0.note)) }
    }

    /// Removes fixed-cost payments that are still waiting in "To check".
    static func removeUncheckedFixedCosts(context: ModelContext) {
        let keys = fixedKeys(context: context)
        let pending = (try? context.fetch(FetchDescriptor<Expense>(predicate: #Predicate<Expense> { $0.needsReview == true }))) ?? []
        let fixed = importedFixedCosts(in: pending, keys: keys)
        guard !fixed.isEmpty else { return }
        for expense in fixed {
            BankSync.dismiss(externalID: expense.externalID)
            context.delete(expense)
        }
        context.saveOrReport()
    }

    /// Removes the given imported fixed-cost expenses.
    static func remove(_ expenses: [Expense], context: ModelContext) {
        for expense in expenses {
            BankSync.dismiss(externalID: expense.externalID)
            context.delete(expense)
        }
        context.saveOrReport()
    }
}

// MARK: - Planned payments and the bank

/// Recognises the bank payment of a planned payment, marks it as paid
/// and keeps it out of your expenses (it's already deducted as a planned payment).
@MainActor
enum PlannedMatcher {
    private static let day: TimeInterval = 86_400

    static func matches(_ planned: PlannedPayment, merchantKey: String, amount: Decimal, date: Date) -> Bool {
        let days = abs(date.timeIntervalSince(planned.date)) / day
        let keys = [planned.payeeKey, MerchantKey.make(planned.name)].filter { !$0.isEmpty }
        // Same payee, roughly the same amount, around the planned date.
        if keys.contains(merchantKey), days <= 10, abs(amount - planned.money) <= max(1, planned.money / 4) {
            return true
        }
        // Any payee, but exactly the planned amount within a few days.
        // Only for larger amounts: small round amounts (like € 20) are too common.
        return planned.money >= 100 && days <= 4 && amount == planned.money
    }

    /// Links an imported bank expense to a planned payment by hand: the payment counts as paid,
    /// the expense is removed, and the payee is remembered for next time.
    static func link(_ expense: Expense, to payment: PlannedPayment, context: ModelContext) {
        if payment.payeeKey.isEmpty {
            payment.payeeKey = MerchantKey.make(expense.note)
            payment.payeeName = expense.note
        }
        markPaid(payment, amount: expense.money, date: expense.date, externalID: expense.externalID)
        BankSync.dismiss(externalID: expense.externalID)
        context.delete(expense)
        context.saveOrReport()
    }

    /// Matches bank transactions with planned payments. Returns the IDs of all transactions
    /// that belong to a planned payment (also ones matched before), so they aren't imported.
    @discardableResult
    static func match(_ transactions: [FetchedTransaction], context: ModelContext) -> Set<String> {
        let planned = (try? context.fetch(FetchDescriptor<PlannedPayment>(sortBy: [SortDescriptor(\.date)]))) ?? []
        var used = Set(planned.map(\.externalID).filter { !$0.isEmpty })
        var changed = false
        // Also payments you ticked off yourself: their bank payment shouldn't become an expense either.
        for payment in planned where payment.externalID.isEmpty && !payment.isCash {
            let candidates = transactions.filter {
                $0.isDebit && !used.contains($0.id)
                    && matches(payment, merchantKey: $0.merchantKey, amount: $0.amount, date: $0.date)
            }
            guard let best = candidates.min(by: {
                abs($0.date.timeIntervalSince(payment.date)) < abs($1.date.timeIntervalSince(payment.date))
            }) else { continue }
            markPaid(payment, amount: best.amount, date: best.date, externalID: best.id)
            used.insert(best.id)
            changed = true
        }
        if changed {
            context.saveOrReport()
        }
        return used
    }

    /// Bank expenses that are really a planned payment (imported before you planned it,
    /// or before it was recognised) are removed, and the planned payment is marked as paid.
    static func absorbImportedExpenses(context: ModelContext) {
        let planned = (try? context.fetch(FetchDescriptor<PlannedPayment>())) ?? []
        guard !planned.isEmpty else { return }
        // Not pending ones: their booked payment is matched with the planned payment once it arrives.
        let bankExpenses = ((try? context.fetch(FetchDescriptor<Expense>())) ?? [])
            .filter { $0.source == "bank" && !$0.isPending }
        var changed = false
        for expense in bankExpenses {
            if planned.contains(where: { !$0.externalID.isEmpty && $0.externalID == expense.externalID }) {
                BankSync.dismiss(externalID: expense.externalID)
                context.delete(expense)
                changed = true
                continue
            }
            let key = MerchantKey.make(expense.note)
            if let payment = planned.first(where: {
                $0.externalID.isEmpty && !$0.isCash
                    && matches($0, merchantKey: key, amount: expense.money, date: expense.date)
            }) {
                markPaid(payment, amount: expense.money, date: expense.date, externalID: expense.externalID)
                BankSync.dismiss(externalID: expense.externalID)
                context.delete(expense)
                changed = true
            }
        }
        if changed {
            context.saveOrReport()
        }
    }

    private static func markPaid(_ payment: PlannedPayment, amount: Decimal, date: Date, externalID: String) {
        payment.isPaid = true
        payment.paidDate = date
        payment.externalID = externalID
        payment.money = amount
    }
}

// MARK: - Fixed cost monitor

struct FixedCostChange: Identifiable {
    let id: String
    let template: FixedCostTemplate
    let newAmount: Decimal
}

@MainActor
enum FixedCostMonitor {
    /// Compares recurring payments from the bank with your default fixed costs.
    static func check(context: ModelContext) async throws
        -> (changes: [FixedCostChange], newPayments: [RecurringSuggestion]) {
        let from = Calendar.current.date(byAdding: .day, value: -185, to: .now) ?? .now
        let fetched = try await BankLink.fetchTransactions(context: context, from: from)
        let suggestions = RecurringDetector.detect(fetched.transactions, ownIBANs: fetched.ownIBANs)
        let templates = (try? context.fetch(FetchDescriptor<FixedCostTemplate>())) ?? []

        var changes: [FixedCostChange] = []
        var matchedSuggestions: Set<String> = []
        for template in templates {
            let key = MerchantKey.make(template.name)
            let linked = template.bankKeyList
            let candidates = suggestions.filter {
                $0.merchantKey == key || linked.contains($0.merchantKey)
                    || $0.name.localizedCaseInsensitiveCompare(template.name) == .orderedSame
            }
            guard let closest = candidates.min(by: { abs($0.amount - template.money) < abs($1.amount - template.money) })
            else { continue }
            matchedSuggestions.insert(closest.id)
            let difference = abs(closest.amount - template.money)
            if difference > max(2, template.money * 5 / 100) && difference < template.money * 6 / 10 {
                changes.append(FixedCostChange(id: template.key, template: template, newAmount: closest.amount))
            }
        }

        let newPayments = suggestions.filter { suggestion in
            !matchedSuggestions.contains(suggestion.id)
                && !templates.contains {
                    MerchantKey.make($0.name) == suggestion.merchantKey || $0.bankKeyList.contains(suggestion.merchantKey)
                }
                && (!suggestion.amountVaries || suggestion.count >= 5)
        }
        return (changes, newPayments)
    }

    /// Cost per year of a default fixed cost.
    static func yearlyAmount(_ template: FixedCostTemplate) -> Decimal {
        switch template.frequency {
        case .weekly: return template.money * 52
        case .monthly: return template.money * 12
        case .quarterly: return template.money * 4
        case .yearly: return template.money
        }
    }
}

// MARK: - Notifications

@MainActor
enum Notifications {
    enum Kind: String, CaseIterable {
        case payday = "notifyPayday"
        case budget = "notifyBudget"
        case weekly = "notifyWeekly"
        case fixedCostChanges = "notifyFixedCostChanges"
        case planned = "notifyPlanned"
        case fixedCosts = "notifyFixedCosts"
        case bankAccess = "notifyBankAccess"
        case accountShort = "notifyAccountShort"
        case subscriptions = "notifySubscriptions"
    }

    /// How many days before a fixed cost is charged its reminder comes (0 = on the day).
    static let fixedCostDaysKey = "notifyFixedCostsDays"
    static let fixedCostDaysRange = 0...14
    private static let fixedCostPrefix = "fixed-"

    static var fixedCostDays: Int {
        let defaults = UserDefaults.standard
        guard defaults.object(forKey: fixedCostDaysKey) != nil else { return 1 }
        return min(max(defaults.integer(forKey: fixedCostDaysKey), fixedCostDaysRange.lowerBound),
                   fixedCostDaysRange.upperBound)
    }

    private static let sentBudgetAlertsKey = "sentBudgetAlerts"

    static func isEnabled(_ kind: Kind) -> Bool {
        // The ones about your bank are on unless you turn them off: without them you'd miss payments.
        UserDefaults.standard.object(forKey: kind.rawValue) as? Bool ?? [.bankAccess, .accountShort, .subscriptions].contains(kind)
    }

    static func requestPermission() async -> Bool {
        (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])) ?? false
    }

    static func send(id: String, title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let request = UNNotificationRequest(identifier: id, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    /// Plans the payday reminder and the weekly summary (with today's numbers).
    static func reschedule(context: ModelContext) {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: ["payday", "weekly-summary"])
        reschedulePlanned(context: context)
        rescheduleFixedCosts(context: context)
        rescheduleBankAccess(context: context)
        rescheduleSubscriptions(context: context)

        let periods = (try? context.fetch(FetchDescriptor<BudgetPeriod>(sortBy: [SortDescriptor(\.startDate)]))) ?? []
        guard let current = periods.last(where: { $0.isCurrent }) else { return }
        let calendar = Calendar.current

        if isEnabled(.payday) {
            var components = calendar.dateComponents([.year, .month, .day], from: current.endDate)
            components.hour = 9
            let content = UNMutableNotificationContent()
            content.title = L("It's payday")
            content.body = L("Open Budget to check your income and fixed costs for the new period.")
            content.sound = .default
            let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
            center.add(UNNotificationRequest(identifier: "payday", content: content, trigger: trigger))
        }

        if isEnabled(.weekly) {
            var components = DateComponents()
            components.weekday = 1  // Sunday
            components.hour = 18
            let content = UNMutableNotificationContent()
            content.title = L("Your week in Budget")
            content.body = SurvivalNumbers.summary(context: context) ?? L("Open Budget to see how you're doing.")
            content.sound = .default
            let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
            center.add(UNNotificationRequest(identifier: "weekly-summary", content: content, trigger: trigger))
        }
    }

    /// A week and a day before a bank stops giving Budget access.
    static func rescheduleBankAccess(context: ModelContext) {
        let center = UNUserNotificationCenter.current()
        let ids = ["bank-access-week", "bank-access-day"]
        center.removePendingNotificationRequests(withIdentifiers: ids)
        let connections = (try? context.fetch(FetchDescriptor<BankConnection>())) ?? []
        // Per bank the newest connection counts.
        let newest = Dictionary(grouping: connections, by: \.bankName).values.compactMap { $0.max { $0.validUntil < $1.validUntil } }
        guard isEnabled(.bankAccess), let first = newest.filter(\.isValid).min(by: { $0.validUntil < $1.validUntil }) else { return }
        let calendar = Calendar.current
        for (id, days) in zip(ids, [BankAccess.warningDays, 1]) {
            guard let day = calendar.date(byAdding: .day, value: -days, to: first.validUntil) else { continue }
            var components = calendar.dateComponents([.year, .month, .day], from: day)
            components.hour = 10
            guard let fireDate = calendar.date(from: components), fireDate > .now else { continue }
            let content = UNMutableNotificationContent()
            content.title = L("Connect \(first.bankName) again")
            content.body = BankAccess.text(for: first, now: fireDate)
            content.sound = .default
            let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
            center.add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
        }
    }

    static func cancelPlanned(key: String) {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ["planned-" + key])
    }

    /// At 9:00, a week before the last day to cancel a subscription.
    static func rescheduleSubscriptions(context: ModelContext) {
        let center = UNUserNotificationCenter.current()
        let templates = (try? context.fetch(FetchDescriptor<FixedCostTemplate>())) ?? []
        center.removePendingNotificationRequests(withIdentifiers: templates.map { "cancel-" + $0.key })
        guard isEnabled(.subscriptions) else { return }
        let calendar = Calendar.current
        for template in templates {
            guard let last = template.nextCancelBy(),
                  let day = calendar.date(byAdding: .day, value: -7, to: last) else { continue }
            var components = calendar.dateComponents([.year, .month, .day], from: day)
            components.hour = 9
            guard let fireDate = calendar.date(from: components), fireDate > .now else { continue }
            let content = UNMutableNotificationContent()
            content.title = L("Keep \(template.name)?")
            content.body = L("You can cancel until \(last.shortDayTitle). It costs \(FixedCostMonitor.yearlyAmount(template).asCurrency) a year.")
            content.sound = .default
            let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
            center.add(UNNotificationRequest(identifier: "cancel-" + template.key, content: content, trigger: trigger))
        }
    }

    /// A reminder at 9:00 the day before each upcoming planned payment.
    static func reschedulePlanned(context: ModelContext) {
        let center = UNUserNotificationCenter.current()
        let planned = (try? context.fetch(FetchDescriptor<PlannedPayment>())) ?? []
        center.removePendingNotificationRequests(withIdentifiers: planned.map { "planned-" + $0.key })
        guard isEnabled(.planned) else { return }
        let calendar = Calendar.current
        for payment in planned where !payment.isPaid {
            guard let dayBefore = calendar.date(byAdding: .day, value: -1, to: payment.date) else { continue }
            var components = calendar.dateComponents([.year, .month, .day], from: dayBefore)
            components.hour = 9
            guard let fireDate = calendar.date(from: components), fireDate > .now else { continue }
            let content = UNMutableNotificationContent()
            content.title = L("Tomorrow: ") + payment.name
            content.body = L("You planned to pay ") + payment.money.asCurrency + L(". It's already deducted from what you have left.")
            content.sound = .default
            let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
            center.add(UNNotificationRequest(identifier: "planned-" + payment.key, content: content, trigger: trigger))
        }
    }

    /// A reminder at 9:00, a set number of days before each fixed cost is charged (next 6 weeks).
    /// Costs you already paid this period (seen at the bank or ticked off) are skipped.
    static func rescheduleFixedCosts(context: ModelContext) {
        let center = UNUserNotificationCenter.current()
        let enabled = isEnabled(.fixedCosts)
        let reminders = enabled ? fixedCostReminders(context: context) : []
        Task {
            let pending = await center.pendingNotificationRequests()
            let old = pending.map(\.identifier).filter { $0.hasPrefix(fixedCostPrefix) }
            center.removePendingNotificationRequests(withIdentifiers: old)
            for reminder in reminders {
                try? await center.add(reminder)
            }
        }
    }

    private static func fixedCostReminders(context: ModelContext, now: Date = .now) -> [UNNotificationRequest] {
        let calendar = Calendar.current
        let daysBefore = fixedCostDays
        let today = calendar.startOfDay(for: now)
        guard let windowEnd = calendar.date(byAdding: .day, value: 42 + daysBefore, to: today) else { return [] }

        let templates = (try? context.fetch(FetchDescriptor<FixedCostTemplate>(sortBy: [SortDescriptor(\.sortOrder)]))) ?? []
        let periods = (try? context.fetch(FetchDescriptor<BudgetPeriod>(sortBy: [SortDescriptor(\.startDate)]))) ?? []
        let current = periods.last { $0.isCurrent }
        let stamp = Date.ISO8601FormatStyle(timeZone: .current).year().month().day()

        var requests: [UNNotificationRequest] = []
        for template in templates where template.money > 0 {
            for date in template.spec.chargeDates(from: today, to: windowEnd, calendar: calendar) {
                if let current, current.contains(date), isPaid(template, in: current) { continue }
                guard let reminderDay = calendar.date(byAdding: .day, value: -daysBefore, to: date) else { continue }
                var components = calendar.dateComponents([.year, .month, .day], from: reminderDay)
                components.hour = 9
                guard let fireDate = calendar.date(from: components), fireDate > now else { continue }

                let content = UNMutableNotificationContent()
                let when: String
                switch daysBefore {
                case 0: when = L("Today")
                case 1: when = L("Tomorrow")
                default: when = L("In \(daysBefore) days")
                }
                content.title = "\(when): \(template.name)"
                let verb = template.isSavings ? L("goes to savings") : L("will be charged")
                content.body = L("\(template.money.asCurrency) \(verb) on \(date.shortDayTitle).")
                content.sound = .default
                let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
                let id = fixedCostPrefix + template.key + "-" + date.formatted(stamp)
                requests.append(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
            }
        }
        // iOS keeps at most 64 pending notifications per app; leave room for the others.
        return Array(requests.sorted { fireDate(of: $0) < fireDate(of: $1) }.prefix(40))
    }

    /// Already paid in this period: ticked off, or the full amount seen at the bank.
    private static func isPaid(_ template: FixedCostTemplate, in period: BudgetPeriod) -> Bool {
        let copies = (period.fixedCosts ?? []).filter { $0.templateKey == template.key }
        guard !copies.isEmpty else { return false }
        return copies.allSatisfy { cost in
            cost.markedPaid || (!cost.markedUnpaid && cost.paidMoney > 0 && cost.paidMoney >= cost.money)
        }
    }

    private static func fireDate(of request: UNNotificationRequest) -> Date {
        (request.trigger as? UNCalendarNotificationTrigger)?.nextTriggerDate() ?? .distantFuture
    }

    /// Sends one alert per category per period when 80% and when 100% of the budget is used.
    static func checkBudgets(context: ModelContext) {
        guard isEnabled(.budget) else { return }
        let periods = (try? context.fetch(FetchDescriptor<BudgetPeriod>(sortBy: [SortDescriptor(\.startDate)]))) ?? []
        guard let current = periods.last(where: { $0.isCurrent }) else { return }
        let expenses = (try? context.fetch(FetchDescriptor<Expense>())) ?? []
        let categories = (try? context.fetch(FetchDescriptor<BudgetCategory>())) ?? []

        let defaults = UserDefaults.standard
        var sent = Set(defaults.stringArray(forKey: sentBudgetAlertsKey) ?? [])
        let periodKey = String(Int(current.startDate.timeIntervalSince1970))

        for category in categories where current.budget(for: category) > 0 {
            let budget = PeriodManager.effectiveBudget(category: category, period: current,
                                                       periods: periods, expenses: expenses)
            guard budget > 0 else { continue }
            let spent = PeriodManager.spent(in: current, category: category, expenses: expenses)
            let ratio = spent.fraction(of: budget)
            let level = ratio >= 1 ? 100 : (ratio >= 0.8 ? 80 : 0)
            guard level > 0 else { continue }
            let key = "\(periodKey)|\(category.name)|\(level)"
            guard !sent.contains(key) else { continue }
            sent.insert(key)
            if level == 100 {
                send(id: key, title: L("\(category.name): budget used up"),
                     body: L("You've spent \(spent.asCurrency) of \(budget.asCurrency) this period."))
            } else {
                send(id: key, title: L("\(category.name): 80% of your budget"),
                     body: L("\((budget - spent).asCurrency) left of \(budget.asCurrency) this period."))
            }
        }
        defaults.set(Array(sent.suffix(500)), forKey: sentBudgetAlertsKey)
    }
}

// MARK: - Forecast, trends and insights

@MainActor
enum Insights {
    /// Where you'll end up if you keep spending at the current pace. Nil early in the period.
    static func forecast(period: BudgetPeriod, spent: Decimal, carried: Decimal = 0) -> (spent: Decimal, left: Decimal)? {
        guard period.isCurrent else { return nil }
        let calendar = Calendar.current
        let totalDays = calendar.dateComponents([.day], from: period.startDate, to: period.endDate).day ?? 0
        let elapsed = (calendar.dateComponents([.day], from: period.startDate,
                                                to: calendar.startOfDay(for: .now)).day ?? 0) + 1
        guard elapsed >= 3, totalDays > elapsed else { return nil }
        let projected = (spent / Decimal(elapsed) * Decimal(totalDays)).roundedToCents
        return (projected, carried + period.availableToSpend - projected)
    }

    /// Share of the period that has passed (0...1).
    static func elapsedFraction(of period: BudgetPeriod) -> Double {
        let total = period.endDate.timeIntervalSince(period.startDate)
        guard total > 0 else { return 1 }
        return min(max(Date.now.timeIntervalSince(period.startDate) / total, 0), 1)
    }

    /// Short messages like "Dining out: on track for €210, 40% more than usual (€150)".
    static func categoryInsights(current: BudgetPeriod, periods: [BudgetPeriod],
                                 expenses: [Expense], categories: [BudgetCategory]) -> [String] {
        guard !current.isUpcoming else { return [] }
        let fraction = elapsedFraction(of: current)
        guard !current.isCurrent || fraction >= 0.25 else { return [] }
        let previous = Array(periods.filter { $0.startDate < current.startDate }.suffix(6))
        guard previous.count >= 2 else { return [] }

        var results: [(difference: Decimal, text: String)] = []
        for category in categories {
            let history = previous.map { PeriodManager.spent(in: $0, category: category, expenses: expenses) }
            let average = (history.reduce(0, +) / Decimal(history.count)).roundedToCents
            guard average >= 20 else { continue }
            let spentNow = PeriodManager.spent(in: current, category: category, expenses: expenses)
            let expected = current.isCurrent ? (spentNow / Decimal(max(fraction, 0.01))).roundedToCents : spentNow
            let change = (expected - average).fraction(of: average)
            guard abs(change) >= 0.3, abs(expected - average) >= 20 else { continue }
            let percent = Int((abs(change) * 100).rounded())
            let prefix = current.isCurrent ? L("on track for") : L("spent")
            let text = change > 0
                ? L("\(category.name): \(prefix) \(expected.asCurrency), \(percent)% more than usual (\(average.asCurrency))")
                : L("\(category.name): \(prefix) \(expected.asCurrency), \(percent)% less than usual (\(average.asCurrency))")
            results.append((abs(expected - average), text))
        }
        return results.sorted { $0.difference > $1.difference }.prefix(3).map { $0.text }
    }
}

// MARK: - Savings goals

@MainActor
enum GoalMath {
    /// Saved so far: money added by hand plus the linked savings fixed cost in every period since the goal started.
    static func progress(of goal: SavingsGoal, periods: [BudgetPeriod],
                         balances known: [String: Decimal]? = nil) -> Decimal {
        let balances = known ?? Money.accountBalances
        // An account that's only for this goal says it all.
        if !goal.accountUID.isEmpty, let balance = balances[goal.accountUID] { return max(0, balance) }
        guard !goal.linkedSavingsKey.isEmpty else { return goal.saved }
        let goalStart = periods.last(where: { $0.startDate <= goal.createdAt })?.startDate ?? goal.createdAt
        var linked: Decimal = 0
        for period in periods where period.startDate >= goalStart && period.startDate <= .now {
            for cost in period.fixedCosts ?? [] where cost.templateKey == goal.linkedSavingsKey {
                linked += cost.money
            }
        }
        return goal.saved + linked
    }

    /// How much to put aside per period to reach the goal by its deadline.
    static func neededPerPeriod(for goal: SavingsGoal, progress: Decimal) -> Decimal? {
        guard let deadline = goal.deadline, deadline > .now else { return nil }
        let remaining = goal.target - progress
        guard remaining > 0 else { return 0 }
        let months = Calendar.current.dateComponents([.month], from: .now, to: deadline).month ?? 0
        return (remaining / Decimal(max(months, 1))).roundedToCents
    }
}
