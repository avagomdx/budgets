import SwiftUI
import SwiftData

// MARK: - Model

/// Money that came into one of your bank accounts. It's shown in Transactions, and you say what it
/// is: someone paying you back, income that's already counted, extra income, cash you deposited,
/// a refund, or nothing to count.
@Model
final class IncomingPayment {
    /// Bank transaction ID.
    var externalID: String = ""
    var name: String = ""
    private var amount: Double = 0
    var money: Decimal {
        get { Decimal(money: amount) }
        set { amount = newValue.double }
    }
    var date: Date = Date.now
    var accountName: String = ""
    /// The description from the bank (to recognise a cash deposit).
    var details: String = ""
    /// `IncomingKind`, or empty while you haven't said what it is.
    var kindRaw: String = ""
    var createdAt: Date = Date.now
    /// The payment this pays back (`IncomingKind.payback`), and for how many people.
    var expense: Expense?
    var people: Int = 1

    init(externalID: String, name: String, amount: Decimal, date: Date, accountName: String, details: String) {
        self.externalID = externalID
        self.name = name
        self.amount = amount.double
        self.date = date
        self.accountName = accountName
        self.details = details
        self.createdAt = .now
    }

    var kind: IncomingKind? {
        IncomingKind(rawValue: kindRaw)
    }

    var needsCheck: Bool { kind == nil }

    /// Paid back in cash (added by you, not from the bank).
    var isCashPayback: Bool { externalID.hasPrefix(IncomingPayments.cashPrefix) }

    /// What it is, for lists: "Paid back · Dinner".
    var kindText: String? {
        guard let kind else { return nil }
        if kind == .payback, let expense, !expense.note.isEmpty {
            return kind.shortTitle + " · " + expense.title
        }
        return kind.shortTitle
    }
}

enum IncomingKind: String, CaseIterable, Identifiable {
    case payback, income, extra, cash, refund, transfer

    var id: String { rawValue }

    var title: String {
        switch self {
        case .payback: return L("Paid back to you")
        case .income: return L("Salary or regular income")
        case .extra: return L("Extra income")
        case .cash: return L("Cash I deposited")
        case .refund: return L("Refund from a shop")
        case .transfer: return L("Don't count it")
        }
    }

    var explanation: String {
        switch self {
        case .payback: return L("Someone's part of something you paid. Only your own part keeps counting.")
        case .income: return L("Already counted in your period's income.")
        case .extra: return L("Adds to what you can spend this period.")
        case .cash: return L("Comes off your cash. Your bank balance already includes it.")
        case .refund: return L("Lowers what you spent in a category.")
        case .transfer: return L("For example from your own savings. Not counted anywhere.")
        }
    }

    var icon: String {
        switch self {
        case .payback: return "person.2.circle.fill"
        case .income: return "arrow.down.circle.fill"
        case .extra: return "plus.circle.fill"
        case .cash: return "banknote.fill"
        case .refund: return "arrow.uturn.backward.circle.fill"
        case .transfer: return "arrow.left.arrow.right.circle.fill"
        }
    }

    /// Short label in the transaction list.
    var shortTitle: String {
        switch self {
        case .payback: return L("Paid back")
        case .income: return L("Income")
        case .extra: return L("Extra income")
        case .cash: return L("Cash deposited")
        case .refund: return L("Refund")
        case .transfer: return L("Not counted")
        }
    }
}

// MARK: - Recording and choosing what it is

@MainActor
enum IncomingPayments {
    nonisolated static let cashPrefix = "cash|"
    nonisolated static let paybackCashPrefix = "payback|"
    static let extraPrefix = "bank:"
    nonisolated static let depositPrefix = "deposit|"
    static let refundPrefix = "refund|"

    /// "Storting", "Cash deposit" and the like: probably cash you put on your account.
    static func looksLikeCashDeposit(_ text: String) -> Bool {
        let lower = text.lowercased()
        let phrases = ["storting", "stortingsautomaat", "geldstorting", "cash deposit", "deposit at", "bargeld",
                       "einzahlung"]
        return phrases.contains { lower.contains($0) }
    }

    /// What it probably is, for preselecting a choice.
    static func suggestion(for payment: IncomingPayment) -> IncomingKind? {
        looksLikeCashDeposit(payment.name + " " + payment.details) ? .cash : nil
    }

    /// Saves new incoming bank payments. Transfers between your own accounts and regular income
    /// are recognised by themselves; the rest is left for you to check. Returns how many are new.
    @discardableResult
    static func record(_ transactions: [FetchedTransaction], ownIBANs: Set<String>,
                       history: [FetchedTransaction], context: ModelContext) -> Int {
        let incoming = transactions.filter { !$0.isDebit && !$0.isPending }
        guard !incoming.isEmpty else { return 0 }
        let existing = Set(((try? context.fetch(FetchDescriptor<IncomingPayment>())) ?? []).map(\.externalID))
        let entries = (try? context.fetch(FetchDescriptor<IncomeEntry>())) ?? []
        let extraKeys = Set(entries.map(\.sourceKey).filter { $0.hasPrefix(extraPrefix) })
        let sources = (try? context.fetch(FetchDescriptor<IncomeSource>())) ?? []
        let incomeKeys = Set(sources.map { MerchantKey.make($0.name) })
            .union(RecurringDetector.detect(history, ownIBANs: ownIBANs, incoming: true).map(\.merchantKey))
            .subtracting([""])

        var added = 0
        for transaction in incoming where !existing.contains(transaction.id) {
            let payment = IncomingPayment(externalID: transaction.id, name: transaction.counterparty,
                                          amount: transaction.amount, date: transaction.date,
                                          accountName: transaction.accountName, details: transaction.details)
            if extraKeys.contains(extraPrefix + transaction.id) {
                payment.kindRaw = IncomingKind.extra.rawValue  // imported before as extra income
            } else if ownIBANs.contains(transaction.counterpartyIBAN) {
                payment.kindRaw = IncomingKind.transfer.rawValue
            } else if incomeKeys.contains(transaction.merchantKey) {
                payment.kindRaw = IncomingKind.income.rawValue
            }
            context.insert(payment)
            added += 1
        }
        if added > 0 {
            context.saveOrReport()
        }
        return added
    }

    /// The category of a refund, if it is one.
    static func refundCategory(of payment: IncomingPayment, context: ModelContext) -> BudgetCategory? {
        let id = refundPrefix + payment.externalID
        let match = (try? context.fetch(FetchDescriptor<Expense>(predicate: #Predicate { $0.externalID == id }))) ?? []
        return match.first?.category
    }

    /// Says what it is, and puts it where it belongs (income, cash or a category).
    static func set(_ payment: IncomingPayment, to kind: IncomingKind?, category: BudgetCategory? = nil,
                    expense: Expense? = nil, context: ModelContext) {
        undoEffects(of: payment, context: context)
        payment.kindRaw = kind?.rawValue ?? ""
        switch kind {
        case .payback:
            guard let expense else {
                payment.kindRaw = ""
                break
            }
            payment.people = people(for: payment.money, in: expense)
            payment.expense = expense
            updateRepaid(expense, context: context)
        case .extra:
            let periods = (try? context.fetch(FetchDescriptor<BudgetPeriod>())) ?? []
            if let period = periods.first(where: { $0.contains(payment.date) }) {
                let entry = IncomeEntry(name: payment.name, amount: payment.money, isExtra: true, date: payment.date,
                                        sortOrder: 2000, sourceKey: extraPrefix + payment.externalID)
                context.insert(entry)
                entry.period = period
            }
        case .cash:
            // A withdrawal the other way round: it leaves your wallet.
            context.insert(CashWithdrawal(externalID: depositPrefix + payment.externalID, amount: -payment.money,
                                          date: payment.date, accountName: payment.accountName))
        case .refund:
            // A negative expense in the category, so it lowers what you spent there.
            let expense = Expense(amount: -payment.money, date: payment.date, note: payment.name, category: nil)
            expense.externalID = refundPrefix + payment.externalID
            expense.source = "refund"
            context.insert(expense)
            expense.category = category
        case .income, .transfer, nil:
            break
        }
        context.saveOrReport()
    }

    private static func undoEffects(of payment: IncomingPayment, context: ModelContext) {
        if let expense = payment.expense {
            payment.expense = nil
            payment.people = 1
            updateRepaid(expense, context: context)
        }
        let extraKey = extraPrefix + payment.externalID
        for entry in (try? context.fetch(FetchDescriptor<IncomeEntry>(predicate: #Predicate { $0.sourceKey == extraKey }))) ?? [] {
            context.delete(entry)
        }
        let depositID = depositPrefix + payment.externalID
        for item in (try? context.fetch(FetchDescriptor<CashWithdrawal>(predicate: #Predicate { $0.externalID == depositID }))) ?? [] {
            context.delete(item)
        }
        let refundID = refundPrefix + payment.externalID
        for item in (try? context.fetch(FetchDescriptor<Expense>(predicate: #Predicate { $0.externalID == refundID }))) ?? [] {
            context.delete(item)
        }
    }
}

// MARK: - Paid back by others

extension IncomingPayments {
    /// Adds up what was paid back for a payment (see `Expense.repaidMoney`).
    static func updateRepaid(_ expense: Expense, context: ModelContext) {
        let linked = repayments(of: expense, context: context)
        expense.repaidMoney = linked.reduce(0) { $0 + $1.money }
        expense.repaidPeople = linked.reduce(0) { $0 + max(1, $1.people) }
    }

    /// Who paid back, oldest first.
    static func repayments(of expense: Expense, context: ModelContext) -> [IncomingPayment] {
        let id = expense.persistentModelID
        return ((try? context.fetch(FetchDescriptor<IncomingPayment>(sortBy: [SortDescriptor(\.date)]))) ?? [])
            .filter { $0.expense?.persistentModelID == id }
    }

    /// For how many people an amount is: 2 when it's exactly twice what each person pays.
    nonisolated static func people(amount: Decimal, perPerson: Decimal?, max others: Int) -> Int {
        guard let perPerson, perPerson > 0, others > 1 else { return 1 }
        for count in stride(from: others, through: 2, by: -1)
        where abs(amount - perPerson * Decimal(count)) <= Decimal(count) / 50 {
            return count
        }
        return 1
    }

    static func people(for amount: Decimal, in expense: Expense) -> Int {
        people(amount: amount, perPerson: expense.perPerson, max: expense.splitOthers)
    }

    static func setPeople(_ people: Int, for payment: IncomingPayment, context: ModelContext) {
        payment.people = max(1, people)
        if let expense = payment.expense {
            updateRepaid(expense, context: context)
        }
        context.saveOrReport()
    }

    /// The amount fits: what each person pays (or for a few of them), or what someone else already
    /// paid back for it. Allows 5% or 50 cents, whichever is more, because people round.
    static func fits(_ amount: Decimal, _ expense: Expense, paidAlready: [Decimal]) -> Bool {
        if let perPerson = expense.perPerson {
            let count = people(for: amount, in: expense)
            let expected = perPerson * Decimal(count)
            return abs(amount - expected) <= max(Decimal(1) / 2, expected / 20)
        }
        return paidAlready.contains(amount)
    }

    /// From a day before the payment (someone paid you up front) to 60 days after it.
    static func isInTime(_ payment: IncomingPayment, for expense: Expense) -> Bool {
        let days = payment.date.timeIntervalSince(expense.date) / 86_400
        return days >= -1.5 && days <= 60
    }

    /// The shared payment this most likely pays back: still waiting for others, and the amount fits.
    static func likelyExpense(for payment: IncomingPayment, shared: [Expense]) -> Expense? {
        shared.filter { expense in
            (expense.splitOthers == 0 || expense.isWaitingForOthers)
                && isInTime(payment, for: expense)
                && fits(payment.money, expense, paidAlready: (expense.repayments ?? []).map(\.money))
        }
        .max { $0.date < $1.date }
    }

    /// Someone paid you back in cash: it's added to your cash and counts for the payment.
    static func addCashPayback(_ amount: Decimal, for expense: Expense, context: ModelContext) {
        guard amount > 0 else { return }
        let payment = IncomingPayment(externalID: cashPrefix + UUID().uuidString, name: L("Cash"), amount: amount,
                                      date: .now, accountName: "", details: "")
        context.insert(payment)
        context.insert(CashWithdrawal(externalID: paybackCashPrefix + payment.externalID, amount: amount,
                                      date: payment.date, accountName: ""))
        set(payment, to: .payback, expense: expense, context: context)
    }

    /// It wasn't for this payment after all: money from the bank is to check again, cash you
    /// added is removed.
    static func unlink(_ payment: IncomingPayment, context: ModelContext) {
        set(payment, to: nil, context: context)
        guard payment.isCashPayback else { return }
        let id = paybackCashPrefix + payment.externalID
        for item in (try? context.fetch(FetchDescriptor<CashWithdrawal>(predicate: #Predicate { $0.externalID == id }))) ?? [] {
            context.delete(item)
        }
        context.delete(payment)
        context.saveOrReport()
    }

    /// The payment it paid back was removed (by you, or by the sync): ask again what it is.
    static func releaseOrphans(context: ModelContext) {
        let kind = IncomingKind.payback.rawValue
        let paybacks = (try? context.fetch(FetchDescriptor<IncomingPayment>(predicate: #Predicate { $0.kindRaw == kind }))) ?? []
        let orphans = paybacks.filter { $0.expense == nil }
        guard !orphans.isEmpty else { return }
        for payment in orphans {
            if payment.isCashPayback {
                // The cash itself stays in your wallet, as ordinary added cash.
                let id = paybackCashPrefix + payment.externalID
                for item in (try? context.fetch(FetchDescriptor<CashWithdrawal>(predicate: #Predicate { $0.externalID == id }))) ?? [] {
                    item.externalID = ""
                }
                context.delete(payment)
            } else {
                payment.kindRaw = ""
                payment.people = 1
            }
        }
        context.saveOrReport()
    }
}

// MARK: - Views

/// A row for incoming money in Transactions.
struct IncomingRow: View {
    let payment: IncomingPayment

    var body: some View {
        HStack(spacing: 12) {
            CategoryIcon(icon: payment.kind?.icon ?? "arrow.down.circle.fill",
                         color: payment.needsCheck ? .orange : .green)
            VStack(alignment: .leading, spacing: 2) {
                Text(payment.name.isEmpty ? L("Incoming") : payment.name)
                    .lineLimit(1)
                Group {
                    if let kind = payment.kindText {
                        Text(kind)
                            .lineLimit(1)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("What is it?")
                            .foregroundStyle(.orange)
                    }
                }
                .font(.caption)
            }
            Spacer()
            if payment.needsCheck {
                Circle()
                    .fill(Color.orange)
                    .frame(width: 8, height: 8)
                    .accessibilityLabel("To check")
            }
            Text("+ " + payment.money.asCurrency)
                .monospacedDigit()
                .fontWeight(.medium)
                .foregroundStyle(payment.kind == .transfer ? Color.secondary : Color.green)
        }
        .contentShape(Rectangle())
    }
}

/// Incoming money you haven't said anything about yet, at the top of Transactions.
struct IncomingToCheckSection: View {
    @Query(filter: #Predicate<IncomingPayment> { $0.kindRaw == "" }, sort: \IncomingPayment.date, order: .reverse)
    private var items: [IncomingPayment]
    @Query(filter: #Predicate<Expense> { $0.splitOthers > 0 || $0.repaidPeople > 0 }) private var shared: [Expense]
    @Environment(\.modelContext) private var context
    @Binding var editing: IncomingPayment?

    var body: some View {
        if !items.isEmpty {
            Section {
                ForEach(items) { payment in
                    VStack(alignment: .leading, spacing: 8) {
                        Button {
                            editing = payment
                        } label: {
                            IncomingRow(payment: payment)
                        }
                        .buttonStyle(.plain)
                        // One tap when it fits something you paid for others.
                        if let expense = IncomingPayments.likelyExpense(for: payment, shared: shared) {
                            Button {
                                IncomingPayments.set(payment, to: .payback, expense: expense, context: context)
                            } label: {
                                Label("Paid back for \(expense.title)",
                                      systemImage: "person.2.fill")
                                    .lineLimit(1)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .padding(.leading, 46)
                        }
                    }
                }
            } header: {
                Text("Money in: what is it?")
            } footer: {
                Text("Tap to say what it is, for example someone paying you back.")
            }
        }
    }
}

/// Say what incoming money is.
struct IncomingPaymentSheet: View {
    let payment: IncomingPayment

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Query(sort: \BudgetCategory.sortOrder) private var categories: [BudgetCategory]
    @State private var kind: IncomingKind?
    @State private var category: BudgetCategory?
    @State private var expense: Expense?
    @State private var suggestion: IncomingKind?
    @State private var didLoad = false
    @State private var showsAllKinds = false

    /// Once you picked one that needs another choice, the rest is out of the way.
    private var kindOptions: [IncomingKind] {
        if !showsAllKinds, let kind, kind == .payback || kind == .refund { return [kind] }
        return IncomingKind.allCases
    }

    private var canSave: Bool {
        switch kind {
        case nil: return false
        case .refund: return category != nil
        case .payback: return expense != nil
        default: return true
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("From", value: payment.name.isEmpty ? "?" : payment.name)
                    LabeledContent("Amount") {
                        Text("+ " + payment.money.asCurrency)
                            .foregroundStyle(.green)
                            .monospacedDigit()
                    }
                    LabeledContent("Date", value: payment.date.dayTitle)
                    if !payment.accountName.isEmpty {
                        LabeledContent("To", value: payment.accountName)
                    }
                    if !payment.details.isEmpty {
                        Text(payment.details)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                if payment.isCashPayback {
                    Section {
                        LabeledContent("For", value: payment.expense?.title ?? "")
                        Button("Remove", role: .destructive) {
                            dismiss()
                            Task {
                                // Only after this screen is gone: it still shows the payment.
                                try? await Task.sleep(for: .milliseconds(500))
                                IncomingPayments.unlink(payment, context: context)
                            }
                        }
                    } footer: {
                        Text("Paid back to you in cash. Removing it takes it off your cash again.")
                    }
                } else {
                    kindSection
                }

                if kind == .payback && !payment.isCashPayback {
                    PaidBackForSection(payment: payment, selection: $expense)
                }

                if kind == .refund {
                    Section {
                        Picker("Category", selection: $category) {
                            Text("Choose").tag(BudgetCategory?.none)
                            ForEach(categories) { item in
                                Label(item.name, systemImage: item.icon).tag(BudgetCategory?.some(item))
                            }
                        }
                    } footer: {
                        Text("The refund lowers what you spent in this category.")
                    }
                }
            }
            .navigationTitle("Money in")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        if !payment.isCashPayback {
                            IncomingPayments.set(payment, to: kind, category: category, expense: expense, context: context)
                        }
                        dismiss()
                    }
                    .fontWeight(.semibold)
                    .disabled(!canSave)
                }
            }
            .onAppear {
                guard !didLoad else { return }
                didLoad = true
                let shared = (try? context.fetch(FetchDescriptor<Expense>(
                    predicate: #Predicate { $0.splitOthers > 0 || $0.repaidPeople > 0 }))) ?? []
                let likely = payment.needsCheck ? IncomingPayments.likelyExpense(for: payment, shared: shared) : nil
                expense = payment.expense ?? likely
                suggestion = likely != nil ? .payback : IncomingPayments.suggestion(for: payment)
                kind = payment.kind ?? suggestion
                category = IncomingPayments.refundCategory(of: payment, context: context)
            }
        }
    }

    private var kindSection: some View {
        Section {
            ForEach(kindOptions) { option in
                Button {
                    kind = option
                    showsAllKinds = false
                } label: {
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: option.icon)
                            .font(.title3)
                            .foregroundStyle(Color.accentColor)
                            .frame(width: 28)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(option.title)
                                    .foregroundStyle(.primary)
                                if option == suggestion {
                                    Text("Suggested")
                                        .font(.caption2.weight(.semibold))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Color.accentColor.opacity(0.15), in: Capsule())
                                }
                            }
                            Text(option.explanation)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if kind == option {
                            Image(systemName: "checkmark")
                                .foregroundStyle(Color.accentColor)
                                .fontWeight(.semibold)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            if kindOptions.count == 1 {
                Button("It's something else") { showsAllKinds = true }
            }
        } header: {
            Text("What is it?")
        }
    }
}
