import SwiftData
import SwiftUI

/// Money that left an account while the bank hasn't said what for.
///
/// Trade Republic only sends payments once they're booked, days later, but takes them off the balance
/// right away. So after every sync the change of the balance is compared with the payments that came in:
/// what's left over is a payment that's still on its way, and Budget asks what it was.
struct BalanceGap: Codable, Equatable, Identifiable {
    enum Status: String, Codable {
        case open
        /// "Don't count it": also not once it's booked.
        case dismissed
        /// Something you planned, or a fixed cost: no need to ask.
        case expected
        /// Its booked payment is in, and the payment you made of it took that over.
        case booked
    }

    var id = UUID().uuidString
    var amount: Decimal
    /// When it was seen: the day you paid, or shortly after.
    var date: Date
    var status = Status.open
}

/// What's known about one account since the last sync.
struct BalanceTrail: Codable, Equatable {
    struct Credit: Codable, Equatable {
        var amount: Decimal
        var date: Date
    }

    var account: String
    var balance: Decimal
    /// The booked payments that were in the last sync, and the first day that sync looked at.
    var seen: Set<String>
    var coveredFrom: Date
    var updated: Date
    var gaps: [BalanceGap] = []
    /// Money that came in without a booked payment yet.
    var credits: [Credit] = []

    /// What a sync did to the gaps.
    struct Outcome: Equatable {
        /// Booked payments that explain a gap, by its ID.
        var bookedBy: [String: [String]] = [:]
        /// Gaps that are completely explained now, or that came back on the account.
        var closed: Set<String> = []
        /// Booked payments you said not to count.
        var notCounted: Set<String> = []
    }

    private static let keepDays: Double = 21

    /// Exact amounts again after reading them from storage.
    func inCents() -> BalanceTrail {
        var copy = self
        copy.balance = balance.roundedToCents
        for index in gaps.indices { copy.gaps[index].amount = gaps[index].amount.roundedToCents }
        for index in credits.indices { copy.credits[index].amount = credits[index].amount.roundedToCents }
        return copy
    }

    /// Compares a new balance with the payments booked since the last one.
    mutating func update(balance newBalance: Decimal, booked: [FetchedTransaction], from: Date, now: Date) -> Outcome {
        var outcome = Outcome()
        let start = Calendar.current.startOfDay(for: coveredFrom)
        let fresh = booked.filter { item in
            guard !seen.contains(item.id) else { return false }
            if item.date >= start { return true }
            // Booked on the day you paid, longer ago than the last sync looked.
            return item.isDebit && gaps.contains {
                $0.amount == item.amount && item.date > $0.date.addingTimeInterval(-3 * 86_400)
            }
        }
        // What the balance did that the new payments don't explain.
        var rest = (newBalance - balance).roundedToCents
        for item in fresh { rest += item.isDebit ? item.amount : -item.amount }

        // A booked payment that was a gap before had already left the balance.
        var unmatched: [FetchedTransaction] = []
        for item in fresh where item.isDebit {
            let same = gaps.indices.filter { gaps[$0].amount == item.amount }
            guard let index = same.first(where: { gaps[$0].status == .booked }) ?? same.first else {
                unmatched.append(item)
                continue
            }
            outcome.bookedBy[gaps[index].id, default: []].append(item.id)
            if gaps[index].status == .dismissed { outcome.notCounted.insert(item.id) }
            outcome.closed.insert(gaps[index].id)
            gaps.remove(at: index)
            rest -= item.amount
        }
        for item in fresh where !item.isDebit {
            guard let index = credits.firstIndex(where: { $0.amount == item.amount }) else { continue }
            credits.remove(at: index)
            rest += item.amount
        }
        // Two payments between two syncs are one gap, and are booked one by one.
        for item in unmatched where rest >= item.amount {
            let larger = gaps.indices.filter { gaps[$0].amount >= item.amount }
            guard let index = larger.min(by: { gaps[$0].amount < gaps[$1].amount }) else { continue }
            outcome.bookedBy[gaps[index].id, default: []].append(item.id)
            if gaps[index].status == .dismissed { outcome.notCounted.insert(item.id) }
            gaps[index].amount -= item.amount
            rest -= item.amount
            if gaps[index].amount == 0 {
                outcome.closed.insert(gaps[index].id)
                gaps.remove(at: index)
            }
        }

        if rest < 0 {
            gaps.append(BalanceGap(amount: -rest, date: now))
        } else if rest > 0 {
            if let index = gaps.firstIndex(where: { $0.amount == rest }) {
                // It came back: a reservation that was released.
                outcome.closed.insert(gaps[index].id)
                gaps.remove(at: index)
            } else if !unmatched.contains(where: { $0.amount == rest }) {
                credits.append(Credit(amount: rest, date: now))
            }
        }

        let oldest = now.addingTimeInterval(-Self.keepDays * 86_400)
        gaps.removeAll { $0.date < oldest }
        credits.removeAll { $0.date < oldest }
        balance = newBalance
        seen = Set(booked.map(\.id))
        coveredFrom = from
        updated = now
        return outcome
    }
}

@MainActor
@Observable
final class BalanceGaps {
    static let shared = BalanceGaps()

    private static let key = "balanceTrails"
    /// In `PendingInfo.id` of a payment you made from a gap.
    nonisolated static let prefix = "gap|"

    /// By account ID.
    private(set) var trails: [String: BalanceTrail] = [:] {
        didSet {
            guard trails != oldValue, let data = try? JSONEncoder().encode(trails) else { return }
            defaults.set(data, forKey: Self.key)
        }
    }
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.key),
           let saved = try? JSONDecoder().decode([String: BalanceTrail].self, from: data) {
            trails = saved.mapValues { $0.inCents() }
        }
    }

    func reset() { trails = [:] }

    // MARK: After a sync

    /// `transactions`: everything the bank booked since `from`, with none of the accounts missing.
    func update(accounts: [BankAccountLink], transactions: [FetchedTransaction], from: Date,
                balances: [String: Decimal], home: String, context: ModelContext, now: Date = .now) {
        let names = Dictionary(grouping: accounts, by: \.displayName)
        var updated = trails.filter { trail in accounts.contains { $0.uid == trail.key } }
        for account in accounts {
            guard let balance = balances[account.uid] else { continue }
            let own = transactions.filter { $0.accountName == account.displayName }
            // Only a bank that says nothing but the amount: the others send a payment right away. And
            // only in your own currency, because an exchange rate never fits to the cent.
            guard names[account.displayName]?.count == 1, own.allSatisfy(\.isNameless),
                  !own.isEmpty || updated[account.uid] != nil,
                  account.currency.isEmpty || account.currency.uppercased() == home,
                  own.allSatisfy({ $0.originalCurrency.isEmpty }) else {
                updated[account.uid] = nil
                continue
            }
            guard var trail = updated[account.uid], from <= trail.updated else {
                updated[account.uid] = BalanceTrail(account: account.displayName, balance: balance,
                                                    seen: Set(own.map(\.id)), coveredFrom: from, updated: now)
                continue
            }
            let known = Set(trail.gaps.map(\.id))
            let since = trail.updated
            let outcome = trail.update(balance: balance, booked: own, from: from, now: now)
            settle(outcome, context: context)
            for index in trail.gaps.indices where !known.contains(trail.gaps[index].id) {
                recognise(&trail.gaps[index], since: since, account: account.displayName, context: context)
            }
            updated[account.uid] = trail
        }
        trails = updated
        releaseOld(context: context, now: now)
        context.saveOrReport()
    }

    /// The payment you made of a gap, once the bank booked it: usually it already became the booked
    /// payment (`PendingPayments.reconcile`). Not when it was booked in pieces: then those get its name and category.
    private func settle(_ outcome: BalanceTrail.Outcome, context: ModelContext) {
        guard !outcome.bookedBy.isEmpty || !outcome.closed.isEmpty else { return }
        let all = (try? context.fetch(FetchDescriptor<Expense>())) ?? []
        let notCounted = all.filter { outcome.notCounted.contains($0.externalID) && $0.needsReview }
        for expense in notCounted {
            BankSync.dismiss(expense)
            context.delete(expense)
        }
        let expenses = all.filter { !outcome.notCounted.contains($0.externalID) }
        for id in Set(outcome.bookedBy.keys).union(outcome.closed) {
            guard let expense = expenses.first(where: { $0.pendingInfo?.id == Self.prefix + id }) else { continue }
            let pieces = Set(outcome.bookedBy[id] ?? [])
            for piece in expenses where pieces.contains(piece.externalID) && piece.needsReview {
                if !expense.note.isEmpty {
                    piece.note = expense.note
                    piece.namedByYou = true
                }
                if let category = expense.category { piece.category = category }
                if !expense.hasParts { expense.money = max(expense.money - piece.money, 0) }
            }
            if outcome.closed.contains(id) || expense.money == 0 { context.delete(expense) }
        }
    }

    /// Something you typed in already, or planned: no need to ask.
    private func recognise(_ gap: inout BalanceGap, since: Date, account: String, context: ModelContext) {
        if let expense = Self.typedIn(gap, since: since, in: (try? context.fetch(FetchDescriptor<Expense>())) ?? []) {
            Self.link(expense, to: gap, account: account)
            return
        }
        let planned = ((try? context.fetch(FetchDescriptor<PlannedPayment>())) ?? []).filter { !$0.isPaid && !$0.isCash }
        let amount = gap.amount, date = gap.date
        let costs = ((try? context.fetch(FetchDescriptor<BudgetPeriod>())) ?? []).first(where: \.isCurrent)?.fixedCosts ?? []
        if planned.contains(where: { PlannedMatcher.matches($0, merchantKey: "", amount: amount, date: date) })
            || costs.contains(where: { $0.money == amount }) {
            gap.status = .expected
        }
    }

    private static func typedIn(_ gap: BalanceGap, since: Date, in expenses: [Expense]) -> Expense? {
        let first = Calendar.current.startOfDay(for: since.addingTimeInterval(-86_400))
        return expenses.first {
            $0.source.isEmpty && $0.externalID.isEmpty && !$0.isCash && $0.money == gap.amount && $0.date >= first
        }
    }

    /// Never booked: it stays as a payment you typed in, instead of waiting for the bank forever.
    private func releaseOld(context: ModelContext, now: Date) {
        let waiting = Set(trails.values.flatMap { $0.gaps.map(\.id) })
        for expense in (try? context.fetch(FetchDescriptor<Expense>())) ?? [] where expense.isFromGap {
            guard let id = expense.pendingInfo?.id.dropFirst(Self.prefix.count), !waiting.contains(String(id)),
                  now.timeIntervalSince(expense.date) > 21 * 86_400 else { continue }
            expense.externalID = ""
            expense.source = ""
            expense.paymentMethod = "bank"
        }
    }

    // MARK: Asking

    /// What to ask about: not what you already made a payment of, or typed in just now.
    func toAsk(expenses: [Expense]) -> [BalanceGap] {
        let open = trails.values.flatMap(\.gaps).filter { $0.status == .open }
        guard !open.isEmpty else { return [] }
        let made = Set(expenses.filter(\.isFromGap).compactMap { $0.pendingInfo?.id })
        return open.filter { gap in
            !made.contains(Self.prefix + gap.id)
                && Self.typedIn(gap, since: gap.date.addingTimeInterval(-86_400), in: expenses) == nil
        }
        .sorted { $0.date > $1.date }
    }

    /// Whether the last sync already had this booked payment: then it isn't the one you wait for.
    func hadSeen(_ id: String) -> Bool { trails.values.contains { $0.seen.contains(id) } }

    /// You deleted the payment you made of it.
    func dismiss(pendingID: String) {
        guard pendingID.hasPrefix(Self.prefix) else { return }
        change(String(pendingID.dropFirst(Self.prefix.count))) { $0.status = .dismissed }
    }

    func reopen(pendingID: String) {
        guard pendingID.hasPrefix(Self.prefix) else { return }
        change(String(pendingID.dropFirst(Self.prefix.count))) { $0.status = .open }
    }

    func dismiss(_ gap: BalanceGap) { change(gap.id) { $0.status = .dismissed } }

    func reopen(_ gap: BalanceGap) { change(gap.id) { $0.status = .open } }

    /// The booked payment took over the one you made; its amount is still needed for the next balance.
    func markBooked(pendingID: String) {
        guard pendingID.hasPrefix(Self.prefix) else { return }
        change(String(pendingID.dropFirst(Self.prefix.count))) { $0.status = .booked }
    }

    private func change(_ id: String, _ body: (inout BalanceGap) -> Void) {
        for (uid, trail) in trails {
            guard let index = trail.gaps.firstIndex(where: { $0.id == id }) else { continue }
            var copy = trail
            body(&copy.gaps[index])
            trails[uid] = copy
        }
    }

    /// Makes `expense` the payment of this gap. Less than the whole amount: the rest is asked again.
    func assign(_ gap: BalanceGap, to expense: Expense) {
        guard let (uid, trail) = trails.first(where: { $0.value.gaps.contains { $0.id == gap.id } }),
              let index = trail.gaps.firstIndex(where: { $0.id == gap.id }) else { return }
        var copy = trail
        var part = copy.gaps[index]
        if expense.money < part.amount {
            copy.gaps[index].amount -= expense.money
            part = BalanceGap(amount: expense.money, date: part.date)
            copy.gaps.append(part)
            trails[uid] = copy
        }
        Self.link(expense, to: part, account: trail.account)
    }

    private static func link(_ expense: Expense, to gap: BalanceGap, account: String) {
        let waiting = FetchedTransaction(id: prefix + gap.id, date: gap.date, amount: gap.amount, isDebit: true,
                                         counterparty: "", accountName: account, isPending: true)
        expense.externalID = Expense.pendingExternalID(for: waiting)
        expense.source = "bank"
        expense.accountName = account
        expense.namedByYou = true
    }
}

extension Expense {
    /// Made from money that left your account, before the bank sent the payment.
    var isFromGap: Bool { pendingInfo?.id.hasPrefix(BalanceGaps.prefix) == true }
}

// MARK: - Views

/// "Money out: what was it for?", at the top of Transactions.
struct MoneyOutSection: View {
    @Binding var asking: BalanceGap?
    @Query(sort: \Expense.date, order: .reverse) private var expenses: [Expense]

    var body: some View {
        let gaps = BalanceGaps.shared.toAsk(expenses: expenses)
        if !gaps.isEmpty {
            Section {
                ForEach(gaps) { gap in
                    MoneyOutRow(gap: gap) { asking = gap }
                }
            } header: {
                Text("Money out: what was it for?")
            } footer: {
                Text("This came off your balance, but your bank only sends the payment once it's booked. More than one payment? Change the amount, and the rest stays here. Swipe if it isn't spending.")
            }
        }
    }
}

struct MoneyOutRow: View {
    let gap: BalanceGap
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 12) {
                CategoryIcon(icon: "arrow.up.circle.fill", color: .orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Not booked yet")
                    Text("What was it for?")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                Spacer()
                Circle()
                    .fill(Color.orange)
                    .frame(width: 8, height: 8)
                    .accessibilityLabel("To check")
                Text("− " + gap.amount.asCurrency)
                    .monospacedDigit()
                    .fontWeight(.medium)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .swipeActions(edge: .trailing) {
            Button("Don't count it") {
                BalanceGaps.shared.dismiss(gap)
                Toast.shared.show(L("Not counted"), icon: "minus.circle.fill", color: .secondary, actionTitle: L("Undo")) {
                    BalanceGaps.shared.reopen(gap)
                }
            }
            .tint(.gray)
        }
    }
}
