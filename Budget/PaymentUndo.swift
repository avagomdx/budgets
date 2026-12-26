import Foundation
import SwiftData

/// Everything of a deleted payment, so "Undo" can put it back.
@MainActor
struct DeletedPayment {
    private let amount: Decimal
    private let date: Date
    private let note: String
    private let memo: String
    private let shownName: String
    private let namedByYou: Bool
    private let createdAt: Date
    private let externalID: String
    private let source: String
    private let accountName: String
    private let needsReview: Bool
    private let paymentMethod: String
    private let receipt: Data?
    private let originalMoney: Decimal
    private let originalCurrency: String
    private let splitOthers: Int
    private let splitIncludesMe: Bool
    private let category: BudgetCategory?
    private let parts: [(category: BudgetCategory, amount: Decimal)]
    private let also: [BudgetCategory]
    private let repaymentIDs: [String]

    init(_ expense: Expense, context: ModelContext) {
        amount = expense.money
        date = expense.date
        note = expense.note
        memo = expense.memo
        shownName = expense.shownName
        namedByYou = expense.namedByYou
        createdAt = expense.createdAt
        externalID = expense.externalID
        source = expense.source
        accountName = expense.accountName
        needsReview = expense.needsReview
        paymentMethod = expense.paymentMethod
        receipt = expense.hasReceipt ? expense.receiptData : nil
        originalMoney = expense.originalMoney
        originalCurrency = expense.originalCurrency
        splitOthers = expense.splitOthers
        splitIncludesMe = expense.splitIncludesMe
        category = expense.category
        parts = expense.sortedParts.compactMap { part in part.category.map { ($0, part.money) } }
        also = expense.alsoCounted
        repaymentIDs = expense.isShared ? IncomingPayments.repayments(of: expense, context: context).map(\.externalID) : []
    }

    @discardableResult
    func restore(context: ModelContext) -> Expense {
        let expense = Expense(amount: amount, date: date, note: note, category: nil)
        context.insert(expense)
        expense.memo = memo
        expense.shownName = shownName
        expense.namedByYou = namedByYou
        expense.createdAt = createdAt
        expense.externalID = externalID
        expense.source = source
        expense.accountName = accountName
        expense.needsReview = needsReview
        expense.paymentMethod = paymentMethod
        expense.receiptData = receipt
        expense.hasReceipt = receipt != nil
        expense.originalMoney = originalMoney
        expense.originalCurrency = originalCurrency
        expense.splitOthers = splitOthers
        expense.splitIncludesMe = splitIncludesMe
        // A category you deleted in the meantime is left out.
        expense.category = category.flatMap { $0.modelContext == nil ? nil : $0 }
        let left = parts.filter { $0.category.modelContext != nil }
        if !left.isEmpty { expense.setParts(left, context: context) }
        let others = also.filter { $0.modelContext != nil }
        if !others.isEmpty { expense.setAlso(others) }
        if !repaymentIDs.isEmpty {
            let incoming = (try? context.fetch(FetchDescriptor<IncomingPayment>())) ?? []
            for payment in incoming where repaymentIDs.contains(payment.externalID) {
                IncomingPayments.set(payment, to: .payback, expense: expense, context: context)
            }
        }
        return expense
    }
}

extension PaymentActions {
    /// Deletes payments right away and offers "Undo" for a few seconds.
    static func delete(_ expenses: [Expense], context: ModelContext) {
        guard !expenses.isEmpty else { return }
        let copies = expenses.map { DeletedPayment($0, context: context) }
        let before = BankSync.dismissedValues
        let fromGaps = expenses.filter(\.isFromGap).compactMap { $0.pendingInfo?.id }
        for expense in expenses {
            BankSync.dismiss(expense)
            context.delete(expense)
        }
        context.saveOrReport()
        IncomingPayments.releaseOrphans(context: context)
        let remembered = BankSync.dismissedValues.subtracting(before)
        Toast.shared.show(expenses.count == 1 ? L("Payment deleted") : L("\(expenses.count) payments deleted"),
                          icon: "trash.fill", color: .secondary, actionTitle: L("Undo")) {
            BankSync.forget(ids: remembered)
            copies.forEach { $0.restore(context: context) }
            for id in fromGaps { BalanceGaps.shared.reopen(pendingID: id) }
            context.saveOrReport()
            Haptics.success()
        }
    }
}
