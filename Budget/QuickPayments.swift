import SwiftUI

/// Payments you type in again and again (the same coffee, the same parking), to fill in with one tap.
struct QuickPayment: Identifiable {
    let note: String
    let amount: Decimal
    let category: BudgetCategory
    let isCash: Bool
    let count: Int
    let last: Date

    var id: String { "\(note.lowercased())|\(amount)|\(category.name)|\(isCash)" }

    /// The ones you added at least twice in the last four months, most used first.
    static func suggestions(from expenses: [Expense], now: Date = .now, limit: Int = 6) -> [QuickPayment] {
        let start = Calendar.current.date(byAdding: .month, value: -4, to: now) ?? now
        var found: [String: QuickPayment] = [:]
        for expense in expenses where expense.source.isEmpty && expense.money > 0 && expense.date >= start && !expense.hasParts {
            guard let category = expense.category else { continue }
            let item = QuickPayment(note: expense.note, amount: expense.money, category: category,
                                    isCash: expense.isCash, count: 1, last: expense.date)
            let old = found[item.id]
            found[item.id] = QuickPayment(note: old?.note ?? item.note, amount: item.amount, category: category,
                                          isCash: item.isCash, count: (old?.count ?? 0) + 1, last: max(old?.last ?? item.last, item.last))
        }
        return Array(found.values.filter { $0.count >= 2 }
            .sorted { ($0.count, $0.last) > ($1.count, $1.last) }
            .prefix(limit))
    }
}

struct QuickPaymentRow: View {
    let items: [QuickPayment]
    let onPick: (QuickPayment) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(items) { item in
                    Button {
                        onPick(item)
                        Haptics.selection()
                    } label: {
                        HStack(spacing: 8) {
                            CategoryIcon(category: item.category, size: 26)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(item.note.isEmpty ? item.category.name : item.note)
                                    .font(.footnote.weight(.medium))
                                Text(item.amount.asCurrency)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                            }
                            .lineLimit(1)
                        }
                        .padding(.vertical, 7)
                        .padding(.leading, 8)
                        .padding(.trailing, 12)
                        .background(Color(uiColor: .secondarySystemGroupedBackground), in: Capsule())
                    }
                    .buttonStyle(PressableStyle())
                }
            }
            .padding(.horizontal, 2)
        }
    }
}
