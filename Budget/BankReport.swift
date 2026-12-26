import SwiftUI
import SwiftData

/// What the bank sent at the last sync, and what Budget did with each payment. For when you miss one.
@MainActor
@Observable
final class BankReport {
    static let shared = BankReport()

    enum Outcome: Equatable {
        case toCheck
        case inTransactions
        case fixedCost
        case plannedPayment
        case cash
        case ownAccounts
        case removedByYou
        case alreadyBooked
        case moneyIn
        case leftOut

        /// You can find it in Transactions.
        var isListed: Bool { [.toCheck, .inTransactions, .moneyIn].contains(self) }

        var text: String {
            switch self {
            case .toCheck: return L("In Transactions, to check")
            case .inTransactions: return L("In Transactions")
            case .fixedCost: return L("Fixed cost, already taken off")
            case .plannedPayment: return L("Planned payment, already taken off")
            case .cash: return L("Cash from an ATM")
            case .ownAccounts: return L("Between your own accounts")
            case .removedByYou: return L("Removed by you")
            case .alreadyBooked: return L("Same as a payment that's already booked")
            case .moneyIn: return L("Money in")
            case .leftOut: return L("Not counted")
            }
        }

        var icon: String {
            switch self {
            case .toCheck: return "questionmark.circle.fill"
            case .inTransactions, .moneyIn: return "checkmark.circle.fill"
            case .fixedCost: return "house.circle.fill"
            case .plannedPayment: return "calendar.circle.fill"
            case .cash: return "banknote.fill"
            case .ownAccounts: return "arrow.left.arrow.right.circle.fill"
            case .removedByYou: return "trash.circle.fill"
            case .alreadyBooked: return "equal.circle.fill"
            case .leftOut: return "minus.circle.fill"
            }
        }

        var color: Color {
            switch self {
            case .toCheck: return .orange
            case .inTransactions, .moneyIn: return .green
            default: return .secondary
            }
        }
    }

    struct Line: Identifiable, Equatable {
        let id: String
        let name: String
        let amount: Decimal
        let isDebit: Bool
        let date: Date
        let account: String
        let isPending: Bool
        let outcome: Outcome
    }

    private(set) var lines: [Line] = []
    private(set) var updatedAt: Date?

    init() {}

    /// Call after a sync has added what's new, so it can see what became of each payment.
    func update(transactions: [FetchedTransaction], ownIBANs: Set<String>, plannedIDs: Set<String>,
                withdrawalIDs: Set<String>, context: ModelContext) {
        let expenses = (try? context.fetch(FetchDescriptor<Expense>())) ?? []
        var needsReview: [String: Bool] = [:]
        for expense in expenses where !expense.externalID.isEmpty {
            needsReview[expense.pendingInfo?.id ?? expense.externalID] = expense.needsReview
        }
        let incoming = Set(((try? context.fetch(FetchDescriptor<IncomingPayment>())) ?? []).map(\.externalID))
        let fixedKeys = FixedCostMatcher.fixedKeys(context: context)
        let fixedIDs = FixedCostMatcher.recordedPaymentIDs(context: context)
        let dismissed = BankSync.dismissedValues
        let twins = PendingPayments.bookedTwins(of: transactions.filter(\.isPending),
                                                in: transactions.filter { !$0.isPending })

        func outcome(of item: FetchedTransaction) -> Outcome {
            if let review = needsReview[item.id] { return review ? .toCheck : .inTransactions }
            if ownIBANs.contains(item.counterpartyIBAN) { return .ownAccounts }
            guard item.isDebit else { return incoming.contains(item.id) ? .moneyIn : .leftOut }
            if plannedIDs.contains(item.id) { return .plannedPayment }
            if withdrawalIDs.contains(item.id) || CashWallet.isWithdrawal(item) { return .cash }
            if fixedKeys.contains(item.merchantKey) || fixedIDs.contains(item.id) { return .fixedCost }
            if dismissed.contains(item.id) || dismissed.contains(Expense.pendingPrefix + item.id)
                || dismissed.contains(BankSync.fingerprint(of: item)) { return .removedByYou }
            if twins[item.id] != nil { return .alreadyBooked }
            // A pending payment you planned is matched once the bank books it.
            return item.isPending ? .plannedPayment : .leftOut
        }

        lines = transactions.map {
            Line(id: $0.id, name: $0.counterparty, amount: $0.amount, isDebit: $0.isDebit, date: $0.date,
                 account: $0.accountName, isPending: $0.isPending, outcome: outcome(of: $0))
        }
        updatedAt = .now
    }
}

/// "Missing a payment?": everything the bank sent, with what happened to it.
struct BankReportView: View {
    @Environment(\.modelContext) private var context
    @State private var report = BankReport.shared
    @State private var progress = SyncProgress.shared
    @State private var searchText = ""
    @State private var onlyMissing = false

    private var lines: [BankReport.Line] {
        let query = searchText.trimmingCharacters(in: .whitespaces)
        return report.lines.filter { line in
            (!onlyMissing || !line.outcome.isListed)
                && (query.isEmpty || line.name.localizedCaseInsensitiveContains(query)
                    || line.amount.editableAmount.contains(query))
        }
    }

    var body: some View {
        List {
            Section {
                Picker("Show", selection: $onlyMissing.animation(.budgetChange)) {
                    Text("Everything").tag(false)
                    Text("Not in Transactions").tag(true)
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            } footer: {
                Text("Not in this list? Then your bank hasn't sent it yet. A card payment can take a few days to be booked. Until then you can add it yourself with +.")
            }

            Section {
                if report.updatedAt == nil {
                    Text("Sync first to see what your bank sends.")
                        .foregroundStyle(.secondary)
                } else if lines.isEmpty {
                    Text(searchText.isEmpty ? "Nothing here." : "Your bank didn't send this payment.")
                        .foregroundStyle(.secondary)
                }
                ForEach(lines) { line in
                    row(line)
                }
            } header: {
                if let updatedAt = report.updatedAt {
                    Text("From your bank at \(updatedAt.formatted(date: .omitted, time: .shortened))")
                }
            }

            Section {
                Button {
                    Task { await BankSync.syncIfNeeded(context: context, force: true) }
                } label: {
                    HStack {
                        Label("Sync again", systemImage: "arrow.triangle.2.circlepath")
                        Spacer()
                        if progress.isRunning { ProgressView() }
                    }
                }
                .disabled(progress.isRunning)
            }
        }
        .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .always), prompt: L("Name or amount"))
        .navigationTitle("Missing a payment?")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func row(_ line: BankReport.Line) -> some View {
        HStack(spacing: 12) {
            Image(systemName: line.outcome.icon)
                .font(.title3)
                .foregroundStyle(line.outcome.color)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(line.name)
                    .lineLimit(1)
                Text(line.outcome.text)
                    .font(.caption)
                    .foregroundStyle(line.outcome == .toCheck ? Color.orange : Color.secondary)
                Text([line.date.dayTitle, line.isPending ? L("not booked yet") : nil, line.account.isEmpty ? nil : line.account]
                    .compactMap { $0 }.joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            Text((line.isDebit ? "− " : "+ ") + line.amount.asCurrency)
                .monospacedDigit()
                .foregroundStyle(line.isDebit ? Color.primary : Color.green)
        }
        .accessibilityElement(children: .combine)
    }
}
