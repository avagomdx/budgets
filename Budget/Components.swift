import SwiftUI
import SwiftData
import UIKit

struct CategoryIcon: View {
    let icon: String
    let color: Color
    var size: CGFloat = 34

    var body: some View {
        Image(systemName: icon)
            .font(.system(size: size * 0.45, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(color.gradient, in: RoundedRectangle(cornerRadius: size * 0.28, style: .continuous))
    }
}

extension CategoryIcon {
    init(category: BudgetCategory?, size: CGFloat = 34) {
        self.init(icon: category?.icon ?? "questionmark",
                  color: category?.color ?? .gray,
                  size: size)
    }
}

/// Period switcher: ‹ 20 Nov – 19 Dec ›. The arrows only move between existing periods;
/// "Plan the next period" (where allowed) and "Back to today" are buttons of their own.
struct PeriodSwitcher: View {
    let periods: [BudgetPeriod]
    @Binding var selectedID: PersistentIdentifier?
    /// Shows "Plan the next period" at the last period, creating it so you can plan it.
    var allowsPlanning = false

    @Environment(\.modelContext) private var context

    private var selected: BudgetPeriod? {
        PeriodManager.resolve(selectedID, in: periods)
    }

    private var selectedIndex: Int? {
        guard let selected else { return nil }
        return periods.firstIndex { $0.persistentModelID == selected.persistentModelID }
    }

    private var isLast: Bool {
        (selectedIndex ?? periods.count) >= periods.count - 1
    }

    /// At the last period, which has already started: the next one can be planned.
    private var canPlanNext: Bool {
        guard allowsPlanning, isLast, let selected else { return false }
        return !selected.isUpcoming
    }

    private var subtitle: String {
        guard let selected else { return "" }
        if selected.isCurrent {
            let days = PeriodManager.daysLeft(in: selected)
            return days == 1 ? "1 day to payday" : "\(days) days to payday"
        }
        if selected.isUpcoming { return "Next period" }
        return "Earlier period"
    }

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                arrow("chevron.left", label: "Previous period", isEnabled: (selectedIndex ?? 0) > 0) { step(by: -1) }
                Spacer()
                titles
                Spacer()
                arrow("chevron.right", label: "Next period", isEnabled: !isLast) { step(by: 1) }
            }

            if let selected, !selected.isCurrent {
                Button {
                    select(nil)
                } label: {
                    Label("Back to the current period", systemImage: "arrow.uturn.backward")
                        .font(.subheadline)
                }
                .buttonStyle(.borderless)
            } else if canPlanNext, let selected {
                Button {
                    let next = PeriodManager.planNextPeriod(after: selected, context: context)
                    select(next.persistentModelID)
                } label: {
                    Label("Plan the next period", systemImage: "calendar.badge.plus")
                        .font(.subheadline)
                }
                .buttonStyle(.borderless)
            }
        }
        .padding(.vertical, 2)
    }

    private var titles: some View {
        VStack(spacing: 2) {
            if let selected {
                Text(AppFormat.periodTitle(start: selected.startDate, lastDay: selected.lastDay))
                    .font(.headline)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if selected.isCurrent {
                    // How far along the period is.
                    FillBar(fraction: elapsed(in: selected), height: 4)
                        .frame(width: 130)
                        .padding(.top, 4)
                }
            } else {
                Text("No period").font(.headline)
            }
        }
        .contentTransition(.numericText())
    }

    private func arrow(_ icon: String, label: String, isEnabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.subheadline.weight(.semibold))
                .frame(width: 34, height: 34)
                .background(Color(uiColor: .tertiarySystemFill), in: Circle())
                // Easier to hit than it looks.
                .padding(5)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.4)
        .accessibilityLabel(label)
    }

    private func step(by offset: Int) {
        guard let index = selectedIndex, periods.indices.contains(index + offset) else { return }
        select(periods[index + offset].persistentModelID)
    }

    private func select(_ id: PersistentIdentifier?) {
        Haptics.selection()
        withAnimation(.budgetChange) { selectedID = id }
    }

    private func elapsed(in period: BudgetPeriod) -> Double {
        let length = period.endDate.timeIntervalSince(period.startDate)
        return length > 0 ? Date.now.timeIntervalSince(period.startDate) / length : 0
    }
}

/// A label + amount row, e.g. "Income   + € 3,000.00"
struct AmountRow: View {
    let title: String
    var subtitle: String? = nil
    let amount: Decimal
    var sign: String = ""
    var color: Color = .primary

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            AmountText(amount: amount, sign: sign)
                .foregroundStyle(color)
        }
    }
}

/// Text field for amounts with the currency symbol in front.
struct AmountField: View {
    let placeholder: String
    @Binding var text: String

    var body: some View {
        HStack(spacing: 4) {
            Text(AppFormat.currencySymbol)
                .foregroundStyle(.secondary)
            TextField(placeholder, text: $text)
                .keyboardType(.decimalPad)
                .multilineTextAlignment(.trailing)
                .monospacedDigit()
        }
    }
}

struct ExpenseRow: View {
    let expense: Expense
    /// Show the date instead of the category as subtitle (useful in category detail).
    var showDate = false
    /// In a category's own list: show what it cost you in that category.
    var category: BudgetCategory? = nil

    private var amount: Decimal {
        category.flatMap { expense.counted(in: $0) } ?? expense.money
    }

    /// Under the amount, when it isn't simply what you paid.
    private var amountNote: String? {
        if category != nil {
            return amount == expense.money ? nil : "of " + expense.money.asCurrency
        }
        return expense.repaidMoney == 0 ? nil : expense.netMoney.asCurrency + " for you"
    }

    /// In a category's own list: where else the same money counts.
    private var alsoText: String {
        guard let category, expense.hasAlso else { return "" }
        let others = expense.countedShares.compactMap(\.category)
            .filter { $0.persistentModelID != category.persistentModelID }
            .map(\.name)
        return others.isEmpty ? "" : " · also in " + others.joined(separator: " and ")
    }

    var body: some View {
        HStack(spacing: 12) {
            CategoryIcon(category: category ?? expense.category)
            VStack(alignment: .leading, spacing: 2) {
                Text(expense.note.isEmpty ? (expense.category?.name ?? "Expense") : expense.note)
                    .lineLimit(1)
                HStack(spacing: 4) {
                    if expense.isPending {
                        Label("Pending", systemImage: "clock")
                            .labelStyle(.titleAndIcon)
                            .foregroundStyle(.orange)
                        Text("·")
                    }
                    Text(showDate ? expense.date.dayTitle + alsoText : (expense.categoryText ?? "No category"))
                        .lineLimit(1)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                if !expense.memo.isEmpty {
                    Text(expense.memo)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                if let shared = expense.sharedText {
                    Label(shared, systemImage: "person.2.fill")
                        .font(.caption)
                        .foregroundStyle(expense.isWaitingForOthers ? Color.orange : Color.green)
                }
            }
            Spacer()
            if expense.isCash {
                Image(systemName: "banknote")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Cash")
            }
            if expense.hasReceipt {
                Image(systemName: "paperclip")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if expense.needsReview {
                Circle()
                    .fill(Color.orange)
                    .frame(width: 8, height: 8)
                    .accessibilityLabel("To check")
            }
            VStack(alignment: .trailing, spacing: 2) {
                Text(amount < 0 ? "+ " + (-amount).asCurrency : "− " + amount.asCurrency)
                    .fontWeight(.medium)
                    .foregroundStyle(amount < 0 ? Color.green : Color.primary)
                if let amountNote {
                    Text(amountNote)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .monospacedDigit()
        }
        .contentShape(Rectangle())
    }
}

struct AddExpenseButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label("Add payment", systemImage: "plus")
                .font(.headline)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 4)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .shadow(color: .black.opacity(0.15), radius: 8, y: 3)
        .padding(.horizontal)
        .padding(.bottom, 8)
    }
}

/// A small sheet to type one amount, with Cancel and Save. Used for counting cash and for
/// your bank balance when no bank is connected.
struct AmountSheet: View {
    let title: String
    let message: String
    let initial: Decimal?
    let onSave: (Decimal) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    AmountField(placeholder: "0.00", text: $text)
                        .focused($focused)
                } footer: {
                    Text(message)
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        if let value = text.parsedNonNegativeAmount {
                            onSave(value)
                            dismiss()
                        }
                    }
                    .fontWeight(.semibold)
                    .disabled(text.parsedNonNegativeAmount == nil)
                }
            }
            .onAppear {
                text = initial.map { $0.editableAmount } ?? ""
                focused = true
            }
        }
        .presentationDetents([.medium])
    }
}
