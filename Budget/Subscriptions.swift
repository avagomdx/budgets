import Charts
import SwiftData
import SwiftUI

extension FixedCostTemplate {
    /// The next day to cancel before. For a yearly cost it comes back every year.
    func nextCancelBy(now: Date = .now) -> Date? {
        guard isSubscription, var date = cancelBy else { return nil }
        let today = Calendar.current.startOfDay(for: now)
        guard frequency == .yearly else { return date }
        while date < today, let next = Calendar.current.date(byAdding: .year, value: 1, to: date) { date = next }
        return date
    }
}

// MARK: - Subscriptions

/// Everything you're subscribed to, with what it costs you in a year.
struct SubscriptionsView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \FixedCostTemplate.sortOrder) private var templates: [FixedCostTemplate]
    @Query(sort: \BudgetPeriod.startDate) private var periods: [BudgetPeriod]
    @State private var target: FixedCostEditTarget?

    static let known = ["netflix", "spotify", "disney", "videoland", "hbo", "max", "prime", "youtube", "icloud", "apple", "google",
                        "playstation", "xbox", "nintendo", "adobe", "microsoft", "dropbox", "gym", "basic-fit", "fitness", "audible",
                        "storytel", "krant", "nrc", "volkskrant", "patreon", "claude", "openai", "chatgpt", "swapfiets", "hellofresh",
                        "viaplay", "ziggo", "kpn", "odido", "vodafone", "simyo", "t-mobile", "internet", "phone", "mobile"]

    /// Words of the name, so "max" doesn't match "maximum".
    static func looksLikeOne(_ name: String) -> Bool {
        let text = name.lowercased()
        let words = Set(text.split { !$0.isLetter && $0 != "-" }.map(String.init))
        return known.contains(where: words.contains)
    }

    var body: some View {
        let subscriptions = templates.filter(\.isSubscription)
            .sorted { FixedCostMonitor.yearlyAmount($0) > FixedCostMonitor.yearlyAmount($1) }
        let others = templates.filter { !$0.isSubscription && !$0.isSavings && !$0.isLoan }
            .sorted { Self.looksLikeOne($0.name) && !Self.looksLikeOne($1.name) }
        let yearly = subscriptions.reduce(Decimal(0)) { $0 + FixedCostMonitor.yearlyAmount($1) }
        List {
            Section {
                AmountHeader(title: L("Subscriptions a year"), amount: yearly,
                             note: subscriptions.isEmpty ? L("Choose them below") : (yearly / 12).roundedToCents.asCurrency + L(" a month"))
            }
            if !subscriptions.isEmpty {
                Section {
                    ForEach(subscriptions) { template in
                        Button {
                            open(template)
                        } label: {
                            row(template)
                        }
                        .buttonStyle(.plain)
                        .swipeActions {
                            Button("Not one") {
                                withAnimation(.budgetChange) { template.isSubscription = false }
                                context.saveOrReport()
                            }
                            .tint(.gray)
                        }
                    }
                } footer: {
                    Text("Tap one to set the last day to cancel. You get a reminder a week before.")
                }
            }
            if !others.isEmpty {
                Section {
                    ForEach(others) { template in
                        Button {
                            withAnimation(.budgetChange) { template.isSubscription = true }
                            Haptics.selection()
                            context.saveOrReport()
                        } label: {
                            HStack {
                                AmountRow(title: template.name,
                                          subtitle: Self.looksLikeOne(template.name) ? L("Looks like a subscription") : template.frequency.title,
                                          amount: template.money)
                                Image(systemName: "plus.circle")
                                    .foregroundStyle(Color.accentColor)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                } header: {
                    Text("Your other fixed costs")
                } footer: {
                    Text("Tap one if it's a subscription too.")
                }
            }
        }
        .navigationTitle("Subscriptions")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $target) { target in
            if let current = periods.last(where: { $0.isCurrent }) {
                FixedCostEditView(period: current, target: target)
            }
        }
    }

    private func open(_ template: FixedCostTemplate) {
        let current = periods.last { $0.isCurrent }
        if let cost = (current?.fixedCosts ?? []).first(where: { $0.templateKey == template.key }) {
            target = .edit(cost)
        } else {
            target = .template(template)
        }
    }

    private func row(_ template: FixedCostTemplate) -> some View {
        let cancel = template.nextCancelBy()
        let isSoon = cancel.map { $0 >= Calendar.current.startOfDay(for: .now) && $0 < .now.addingTimeInterval(30 * 86_400) } ?? false
        return HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(template.name)
                Text("\(template.money.asCurrency) · \(template.frequency.title.lowercased())")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let cancel {
                    Text(L("Cancel before ") + cancel.formatted(.dateTime.day().month(.wide).year()))
                        .font(.caption)
                        .foregroundStyle(isSoon ? Color.orange : Color.secondary)
                }
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                AmountText(amount: FixedCostMonitor.yearlyAmount(template))
                    .fontWeight(.medium)
                Text("a year")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .contentShape(Rectangle())
    }
}

// MARK: - Price history

/// What a fixed cost was charged for over time, from your bank payments (or, without those, from
/// your periods). Only the moments it changed.
@MainActor
enum PriceHistory {
    struct Point: Identifiable, Equatable {
        let date: Date
        let amount: Decimal
        var id: Date { date }
    }

    static func points(for template: FixedCostTemplate, payments: [HistoryPayment], periods: [BudgetPeriod]) -> [Point] {
        var keys = Set(template.bankKeyList)
        keys.insert(MerchantKey.make(template.name))
        keys.remove("")
        keys.remove(MerchantKey.namelessKey)
        // One payee can charge several things: keep what's near this price.
        let near = payments.filter { payment in
            keys.contains(MerchantKey.make(payment.name))
                && abs(payment.amount - template.money) <= template.money * Decimal(string: "0.6")!
        }
        var all = near.map { Point(date: $0.date, amount: $0.amount) }
        if all.isEmpty, template.frequency == .monthly {
            all = periods.filter { $0.startDate <= .now }.flatMap { period in
                (period.fixedCosts ?? []).filter { $0.templateKey == template.key }.map { Point(date: period.startDate, amount: $0.money) }
            }
        }
        var changes: [Point] = []
        for point in all.sorted(by: { $0.date < $1.date }) where changes.last?.amount != point.amount {
            changes.append(point)
        }
        return changes
    }
}

/// In the fixed cost editor: opens the history once the price has changed.
struct PriceHistorySection: View {
    let template: FixedCostTemplate
    @Query(sort: \BudgetPeriod.startDate) private var periods: [BudgetPeriod]

    var body: some View {
        let points = PriceHistory.points(for: template, payments: SpendingHistory.shared.payments, periods: periods)
        if points.count > 1, let first = points.first, let last = points.last {
            Section {
                NavigationLink {
                    PriceHistoryView(name: template.name, points: points)
                } label: {
                    HStack {
                        Text("Price history")
                        Spacer()
                        let difference = last.amount - first.amount
                        Text(difference == 0 ? L("Same as at first") : (difference > 0 ? "+ " : "− ") + abs(difference).asCurrency)
                            .foregroundStyle(difference > 0 ? Color.orange : Color.secondary)
                    }
                }
            } footer: {
                Text(L("Since ") + first.date.formatted(.dateTime.month(.wide).year()) + ".")
            }
        }
    }
}

struct PriceHistoryView: View {
    let name: String
    let points: [PriceHistory.Point]

    var body: some View {
        List {
            Section {
                Chart {
                    ForEach(points + [PriceHistory.Point(date: .now, amount: points.last?.amount ?? 0)]) { point in
                        LineMark(x: .value("Date", point.date), y: .value("Price", point.amount.double))
                            .interpolationMethod(.stepEnd)
                            .foregroundStyle(Color.accentColor)
                    }
                    ForEach(points) { point in
                        PointMark(x: .value("Date", point.date), y: .value("Price", point.amount.double))
                            .foregroundStyle(Color.accentColor)
                    }
                }
                .chartYScale(domain: .automatic(includesZero: false))
                .frame(height: 180)
                .padding(.vertical, 6)
            }
            Section {
                ForEach(Array(points.enumerated().reversed()), id: \.element.id) { index, point in
                    HStack {
                        Text(point.date.formatted(.dateTime.day().month(.wide).year()))
                        Spacer()
                        VStack(alignment: .trailing, spacing: 2) {
                            AmountText(amount: point.amount)
                            if index > 0 {
                                let difference = point.amount - points[index - 1].amount
                                Text((difference > 0 ? "+ " : "− ") + abs(difference).asCurrency)
                                    .font(.caption)
                                    .foregroundStyle(difference > 0 ? Color.orange : Color.green)
                                    .monospacedDigit()
                            }
                        }
                    }
                }
            } header: {
                Text("When it changed")
            }
        }
        .navigationTitle(name)
        .navigationBarTitleDisplayMode(.inline)
    }
}
