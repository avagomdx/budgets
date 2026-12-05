import SwiftUI
import SwiftData

// MARK: - Cash wallet

/// Your cash isn't tied to a pay period: it keeps running.
/// Balance = what you last counted − cash expenses since + ATM withdrawals since.
@MainActor
enum CashWallet {
    static let countedKey = "cashOnHand"
    static let countedAtKey = "cashOnHandUpdated"

    static var counted: Decimal {
        Decimal(money: UserDefaults.standard.double(forKey: countedKey))
    }

    static var countedAt: Date? {
        let value = UserDefaults.standard.double(forKey: countedAtKey)
        return value > 0 ? Date(timeIntervalSince1970: value) : nil
    }

    static func setCounted(_ amount: Decimal, at date: Date = .now) {
        UserDefaults.standard.set(amount.double, forKey: countedKey)
        UserDefaults.standard.set(date.timeIntervalSince1970, forKey: countedAtKey)
        HomeAssistant.dataChanged()
    }

    static func restore(counted: Decimal, countedAt: Date?) {
        UserDefaults.standard.set(counted.double, forKey: countedKey)
        UserDefaults.standard.set(countedAt?.timeIntervalSince1970 ?? 0, forKey: countedAtKey)
    }

    /// Until you've counted your cash once, there's nothing to subtract from or add to.
    static func cashExpensesSinceCount(_ expenses: [Expense]) -> [Expense] {
        guard let since = countedAt else { return [] }
        return expenses.filter { $0.isCash && $0.date > since }
    }

    static func withdrawalsSinceCount(_ withdrawals: [CashWithdrawal]) -> [CashWithdrawal] {
        guard let since = countedAt else { return [] }
        return withdrawals.filter { $0.date > since }
    }

    /// Bank expenses that are really ATM withdrawals (imported before they were recognised) are removed.
    static func removeImportedWithdrawals(ids: Set<String>, context: ModelContext) {
        guard !ids.isEmpty else { return }
        let expenses = (try? context.fetch(FetchDescriptor<Expense>())) ?? []
        var changed = false
        for expense in expenses where expense.source == "bank" && ids.contains(expense.externalID) {
            context.delete(expense)
            changed = true
        }
        if changed {
            context.saveOrReport()
        }
    }

    static func balance(expenses: [Expense], withdrawals: [CashWithdrawal]) -> Decimal {
        counted
            - cashExpensesSinceCount(expenses).reduce(0) { $0 + $1.money }
            + withdrawalsSinceCount(withdrawals).reduce(0) { $0 + $1.money }
    }

    // MARK: ATM withdrawals from the bank

    /// ATM withdrawals: "Geldautomaat" / "GEA" at ABN AMRO, "Cash withdrawal" / "ATM" at Revolut and others.
    static func isWithdrawal(_ transaction: FetchedTransaction) -> Bool {
        guard transaction.isDebit else { return false }
        let text = (transaction.counterparty + " " + transaction.details).lowercased()
        let phrases = ["geldautomaat", "geldopname", "cash withdrawal", "atm withdrawal", "chipknip"]
        if phrases.contains(where: { text.contains($0) }) { return true }
        let words = Set(text.split(whereSeparator: { !$0.isLetter }).map(String.init))
        return words.contains("atm") || words.contains("gea")
    }

    /// Records ATM withdrawals as cash (not as spending). Returns the IDs of all withdrawals,
    /// also ones recorded before, so they aren't imported as expenses.
    @discardableResult
    static func recordWithdrawals(_ transactions: [FetchedTransaction], context: ModelContext) -> Set<String> {
        let existing = (try? context.fetch(FetchDescriptor<CashWithdrawal>())) ?? []
        var known = Set(existing.map(\.externalID).filter { !$0.isEmpty })
        var ids: Set<String> = []
        var changed = false
        for transaction in transactions where isWithdrawal(transaction) {
            ids.insert(transaction.id)
            guard !known.contains(transaction.id) else { continue }
            context.insert(CashWithdrawal(externalID: transaction.id, amount: transaction.amount,
                                          date: transaction.date, accountName: transaction.accountName))
            known.insert(transaction.id)
            changed = true
        }
        if changed {
            context.saveOrReport()
        }
        return ids
    }

    /// Turns an imported bank expense into a cash withdrawal (it moved to your cash, it wasn't spent).
    static func convertToWithdrawal(_ expense: Expense, context: ModelContext) {
        context.insert(CashWithdrawal(externalID: expense.externalID, amount: expense.money,
                                      date: expense.date, accountName: ""))
        BankSync.dismiss(externalID: expense.externalID)
        context.delete(expense)
        context.saveOrReport()
    }
}

// MARK: - Cash screen

struct CashWalletView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \Expense.date, order: .reverse) private var expenses: [Expense]
    @Query(sort: \CashWithdrawal.date, order: .reverse) private var withdrawals: [CashWithdrawal]

    /// Read so the screen updates when the count changes.
    @AppStorage("cashOnHandUpdated") private var countedAtValue: Double = 0
    @State private var countText = ""
    @State private var addingWithdrawal = false

    private struct Movement: Identifiable {
        let id: String
        let title: String
        let date: Date
        let amount: Decimal
    }

    private var movements: [Movement] {
        let spent = CashWallet.cashExpensesSinceCount(expenses).map { expense in
            Movement(id: "e-\(expense.persistentModelID.hashValue)",
                     title: expense.note.isEmpty ? (expense.category?.name ?? "Cash expense") : expense.note,
                     date: expense.date, amount: -expense.money)
        }
        let added = CashWallet.withdrawalsSinceCount(withdrawals).map { withdrawal in
            Movement(id: "w-\(withdrawal.persistentModelID.hashValue)",
                     title: "Cash withdrawal",
                     date: withdrawal.date, amount: withdrawal.money)
        }
        return (spent + added).sorted { $0.date > $1.date }
    }

    private var countedText: String {
        guard let countedAt = CashWallet.countedAt else {
            return "You haven't counted your cash yet."
        }
        return "Counted " + CashWallet.counted.asCurrency + " on "
            + countedAt.formatted(.dateTime.day().month(.abbreviated).hour().minute())
    }

    var body: some View {
        let balance = CashWallet.balance(expenses: expenses, withdrawals: withdrawals)

        List {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Cash you have")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Text(balance.asCurrency)
                        .font(.system(size: 36, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(balance < 0 ? Color.red : Color.primary)
                    Text(countedText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
                .id(countedAtValue)
            } footer: {
                Text("Your cash carries on from period to period. Expenses you add with \"Cash\" come off it, and ATM withdrawals from your bank are added to it (they're not counted as spending).")
            }

            Section {
                HStack {
                    Text("Counted now")
                    Spacer()
                    AmountField(placeholder: "0.00", text: $countText)
                }
                Button("Save count") {
                    saveCount()
                }
                .disabled(countText.amountValue == nil)
            } header: {
                Text("Count your cash")
            } footer: {
                Text("Count what's in your wallet now. Everything before this moment is then settled.")
            }

            Section {
                if movements.isEmpty {
                    Text("Nothing since your last count.")
                        .foregroundStyle(.secondary)
                }
                ForEach(movements) { movement in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(movement.title)
                                .lineLimit(1)
                            Text(movement.date.dayTitle)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text((movement.amount >= 0 ? "+ " : "− ") + abs(movement.amount).asCurrency)
                            .monospacedDigit()
                            .foregroundStyle(movement.amount >= 0 ? Color.green : Color.primary)
                    }
                }
                Button {
                    addingWithdrawal = true
                } label: {
                    Label("Add cash by hand", systemImage: "plus")
                }
            } header: {
                Text("Since your last count")
            }
        }
        .navigationTitle("Cash")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $addingWithdrawal) {
            AddWithdrawalView()
        }
    }

    private func saveCount() {
        guard let value = countText.amountValue else { return }
        CashWallet.setCounted(value)
        countText = ""
        Keyboard.dismiss()
    }
}

struct AddWithdrawalView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @State private var amountText = ""
    @State private var date = Date.now

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    AmountField(placeholder: "0.00", text: $amountText)
                    DatePicker("Date", selection: $date, in: ...Date.now)
                } footer: {
                    Text("For cash you got without your bank showing it, for example money someone gave you. Withdrawals from a connected bank are added automatically.")
                }
            }
            .navigationTitle("Add cash")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") {
                        if let amount = amountText.parsedAmount {
                            context.insert(CashWithdrawal(externalID: "", amount: amount, date: date, accountName: ""))
                            context.saveOrReport()
                        }
                        dismiss()
                    }
                    .disabled(amountText.parsedAmount == nil)
                }
            }
        }
    }
}
