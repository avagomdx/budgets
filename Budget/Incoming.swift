import SwiftUI
import SwiftData

// MARK: - Model

/// Money that came into one of your bank accounts. It's shown in Transactions, and you say what it
/// is: income that's already counted, extra income, cash you deposited, a refund, or nothing to count.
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
}

enum IncomingKind: String, CaseIterable, Identifiable {
    case income, extra, cash, refund, transfer

    var id: String { rawValue }

    var title: String {
        switch self {
        case .income: return "Salary or regular income"
        case .extra: return "Extra income"
        case .cash: return "Cash I deposited"
        case .refund: return "Refund"
        case .transfer: return "Don't count it"
        }
    }

    var explanation: String {
        switch self {
        case .income: return "Already counted in your period's income."
        case .extra: return "Adds to what you can spend this period."
        case .cash: return "Comes off your cash. Your bank balance already includes it."
        case .refund: return "Lowers what you spent in a category."
        case .transfer: return "For example from your own savings. Not counted anywhere."
        }
    }

    var icon: String {
        switch self {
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
        case .income: return "Income"
        case .extra: return "Extra income"
        case .cash: return "Cash deposited"
        case .refund: return "Refund"
        case .transfer: return "Not counted"
        }
    }
}

// MARK: - Recording and choosing what it is

@MainActor
enum IncomingPayments {
    static let extraPrefix = "bank:"
    static let depositPrefix = "deposit|"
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
                    context: ModelContext) {
        undoEffects(of: payment, context: context)
        payment.kindRaw = kind?.rawValue ?? ""
        switch kind {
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

// MARK: - Views

/// A row for incoming money in Transactions.
struct IncomingRow: View {
    let payment: IncomingPayment

    var body: some View {
        HStack(spacing: 12) {
            CategoryIcon(icon: payment.kind?.icon ?? "arrow.down.circle.fill",
                         color: payment.needsCheck ? .orange : .green)
            VStack(alignment: .leading, spacing: 2) {
                Text(payment.name.isEmpty ? "Incoming" : payment.name)
                    .lineLimit(1)
                Group {
                    if let kind = payment.kind {
                        Text(kind.shortTitle)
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
    @Binding var editing: IncomingPayment?

    var body: some View {
        if !items.isEmpty {
            Section {
                ForEach(items) { payment in
                    Button {
                        editing = payment
                    } label: {
                        IncomingRow(payment: payment)
                    }
                    .buttonStyle(.plain)
                }
            } header: {
                Text("Money in: what is it?")
            } footer: {
                Text("Tap to say what it is, for example cash you put on your account.")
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
    @State private var didLoad = false

    private var suggestion: IncomingKind? { IncomingPayments.suggestion(for: payment) }

    private var canSave: Bool {
        kind != nil && (kind != .refund || category != nil)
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

                Section {
                    ForEach(IncomingKind.allCases) { option in
                        Button {
                            kind = option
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
                } header: {
                    Text("What is it?")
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
                        IncomingPayments.set(payment, to: kind, category: category, context: context)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                    .disabled(!canSave)
                }
            }
            .onAppear {
                guard !didLoad else { return }
                didLoad = true
                kind = payment.kind ?? suggestion
                category = IncomingPayments.refundCategory(of: payment, context: context)
            }
        }
    }
}
