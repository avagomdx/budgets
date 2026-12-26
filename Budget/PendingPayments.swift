import Foundation
import SwiftData

// MARK: - Payments the bank hasn't booked yet

/// What the bank said about a pending payment, kept with the expense so it can be matched with the
/// booked payment even after you rename the expense. Stored in `externalID` (no database change):
/// "pending|" + base64url(JSON). Version 1.8.0 stored "pending|<bank ID>"; that still works.
struct PendingInfo: Codable, Equatable {
    /// The bank's ID of the pending payment.
    let id: String
    /// The payee as the bank showed it.
    let name: String
    /// The account it was paid from (as BankAccountLink.displayName).
    let account: String
}

extension Expense {
    static let pendingPrefix = "pending|"

    /// A bank payment that isn't booked yet. It's replaced by the booked payment once that arrives.
    var isPending: Bool { externalID.hasPrefix(Self.pendingPrefix) }

    /// The bank's details of a pending payment (nil for other expenses).
    var pendingInfo: PendingInfo? {
        guard isPending else { return nil }
        return Self.decodePending(String(externalID.dropFirst(Self.pendingPrefix.count)), fallbackName: note)
    }

    static func pendingExternalID(for transaction: FetchedTransaction) -> String {
        let info = PendingInfo(id: transaction.id, name: transaction.counterparty, account: transaction.accountName)
        let json = (try? JSONEncoder().encode(info)) ?? Data()
        let base64 = json.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        return pendingPrefix + base64
    }

    static func decodePending(_ text: String, fallbackName: String) -> PendingInfo {
        var base64 = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while base64.count % 4 != 0 { base64 += "=" }
        if let data = Data(base64Encoded: base64),
           let info = try? JSONDecoder().decode(PendingInfo.self, from: data) {
            return info
        }
        // 1.8.0: just the bank ID, without name or account.
        return PendingInfo(id: text, name: fallbackName, account: "")
    }
}

/// Pending bank payments (a card payment the shop hasn't settled, a reservation) are shown right
/// away as expenses. Once the bank books them, the same expense is turned into the booked payment,
/// keeping your category and note, so nothing is counted twice.
@MainActor
enum PendingPayments {
    private static let day: TimeInterval = 86_400

    /// Whether `booked` is the booked version of a pending payment. Banks often give the booked
    /// payment a new ID, a later date, and (with another currency) a slightly different amount.
    static func isSamePayment(pendingAmount: Decimal, pendingDate: Date, pendingName: String,
                              pendingAccount: String = "", booked: FetchedTransaction) -> Bool {
        guard booked.isDebit, !booked.isPending else { return false }
        // Another account is another payment (when both are known).
        if !pendingAccount.isEmpty, !booked.accountName.isEmpty, pendingAccount != booked.accountName {
            return false
        }
        let days = booked.date.timeIntervalSince(Calendar.current.startOfDay(for: pendingDate)) / day
        guard days >= -2, days <= 10 else { return false }
        let pendingKey = MerchantKey.make(pendingName)
        if !pendingKey.isEmpty, pendingKey == booked.merchantKey {
            return abs(booked.amount - pendingAmount) <= max(1, pendingAmount / 10)
        }
        // The name can change too: then only the exact amount, a few days apart.
        return booked.amount == pendingAmount && days <= 5
    }

    static func isSamePayment(_ pending: FetchedTransaction, _ booked: FetchedTransaction) -> Bool {
        isSamePayment(pendingAmount: pending.amount, pendingDate: pending.date,
                      pendingName: pending.counterparty, pendingAccount: pending.accountName, booked: booked)
    }

    /// Updates the pending expenses after a sync:
    /// - still pending: amount and date follow the bank;
    /// - booked now: the expense becomes the booked payment (new ID, amount and date; your category,
    ///   note and check stay);
    /// - gone without a booked payment: cancelled, so it's removed. Not when an account failed to
    ///   sync, because then "gone" can't be told apart from "not fetched".
    /// Returns the IDs of booked payments that took over a pending expense.
    @discardableResult
    static func reconcile(pending: [FetchedTransaction], booked: [FetchedTransaction],
                          allAccountsFetched: Bool, context: ModelContext) -> Set<String> {
        let expenses = (try? context.fetch(FetchDescriptor<Expense>())) ?? []
        let pendingExpenses = expenses.filter(\.isPending)
        guard !pendingExpenses.isEmpty else { return [] }

        let stillPending = Dictionary(pending.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        // Pending payments that no expense has yet, for when the bank gave one a new ID.
        let shownIDs = Set(pendingExpenses.compactMap { $0.pendingInfo?.id })
        var unclaimed = pending.filter { $0.isDebit && !shownIDs.contains($0.id) }
        var known = Set(expenses.map(\.externalID).filter { !$0.isEmpty })
        var tookOver: Set<String> = []

        for expense in pendingExpenses {
            guard let info = expense.pendingInfo else { continue }
            if let current = stillPending[info.id] {
                if expense.money != current.amount { expense.money = current.amount }
                continue
            }
            // The bank's own name and account, not the note: you may have renamed the expense.
            let candidates = booked.filter {
                if expense.isFromGap {
                    // Seen on the balance: exactly this amount, on this account, whenever it's booked.
                    let days = $0.date.timeIntervalSince(expense.date) / day
                    return !known.contains($0.id) && !BalanceGaps.shared.hadSeen($0.id) && $0.isDebit && $0.amount == expense.money
                        && $0.accountName == info.account && days > -4 && days < 21
                }
                return !known.contains($0.id)
                    && isSamePayment(pendingAmount: expense.money, pendingDate: expense.date,
                                     pendingName: info.name, pendingAccount: info.account, booked: $0)
            }
            // The exact amount first, then the closest date.
            if let match = candidates.min(by: { first, second in
                let isExact = (first.amount == expense.money, second.amount == expense.money)
                if isExact.0 != isExact.1 { return isExact.0 }
                return abs(first.date.timeIntervalSince(expense.date)) < abs(second.date.timeIntervalSince(expense.date))
            }) {
                BalanceGaps.shared.markBooked(pendingID: info.id)
                expense.externalID = match.id
                expense.money = match.amount
                expense.date = match.date
                if !match.accountName.isEmpty { expense.accountName = match.accountName }
                known.insert(match.id)
                tookOver.insert(match.id)
            } else if let index = unclaimed.firstIndex(where: {
                $0.amount == expense.money && $0.merchantKey == MerchantKey.make(info.name)
                    && (info.account.isEmpty || $0.accountName == info.account)
            }) {
                // Still pending, with a new ID: the same expense, so your category and check stay.
                expense.externalID = Expense.pendingExternalID(for: unclaimed.remove(at: index))
            } else if allAccountsFetched, !expense.isFromGap {
                context.delete(expense)
            }
        }
        context.saveOrReport()
        return tookOver
    }

    /// Pending payments the bank also sent as booked, with that booked payment's ID.
    ///
    /// Strict on purpose: exactly the same amount, not booked before you paid, and every booked
    /// payment stands for one pending payment. Otherwise a small purchase at a shop you visited
    /// yesterday would be taken for yesterday's and not show up at all.
    static func bookedTwins(of pending: [FetchedTransaction], in booked: [FetchedTransaction]) -> [String: String] {
        var free = booked.filter(\.isDebit)
        var twins: [String: String] = [:]
        for item in pending where item.isDebit {
            let paidOn = Calendar.current.startOfDay(for: item.date)
            guard let index = free.firstIndex(where: {
                $0.amount == item.amount && $0.date >= paidOn && isSamePayment(item, $0)
            }) else { continue }
            twins[item.id] = free.remove(at: index).id
        }
        return twins
    }

    /// Pending payments that should become an expense now: not already shown, not a payment
    /// whose booked version is in the same fetch, not an ATM withdrawal, and not a planned payment
    /// (that's already deducted; it's matched once it's booked).
    static func newCandidates(pending: [FetchedTransaction], booked: [FetchedTransaction],
                              context: ModelContext) -> [FetchedTransaction] {
        let planned = ((try? context.fetch(FetchDescriptor<PlannedPayment>())) ?? []).filter { !$0.isPaid }
        let twins = bookedTwins(of: pending, in: booked)
        return pending.filter { item in
            item.isDebit
                && !CashWallet.isWithdrawal(item)
                && twins[item.id] == nil
                && !planned.contains {
                    PlannedMatcher.matches($0, merchantKey: item.merchantKey, amount: item.amount, date: item.date)
                }
        }
    }
}
