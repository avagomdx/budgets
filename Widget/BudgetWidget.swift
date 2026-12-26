import SwiftUI
import WidgetKit

@main
struct BudgetWidgets: WidgetBundle {
    var body: some Widget {
        BudgetWidget()
    }
}

struct BudgetEntry: TimelineEntry {
    let date: Date
    let data: WidgetData?
}

struct BudgetProvider: TimelineProvider {
    func placeholder(in context: Context) -> BudgetEntry { BudgetEntry(date: .now, data: .example) }

    func getSnapshot(in context: Context, completion: @escaping (BudgetEntry) -> Void) {
        completion(BudgetEntry(date: .now, data: WidgetData.load() ?? (context.isPreview ? .example : nil)))
    }

    /// The app refreshes the widget whenever a number changes. In between only the days count down.
    func getTimeline(in context: Context, completion: @escaping (Timeline<BudgetEntry>) -> Void) {
        let data = WidgetData.load()
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: .now)
        let midnights = (1...7).compactMap { calendar.date(byAdding: .day, value: $0, to: today) }
        completion(Timeline(entries: ([Date.now] + midnights).map { BudgetEntry(date: $0, data: data) }, policy: .atEnd))
    }
}

struct BudgetWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetData.kind, provider: BudgetProvider()) { entry in
            BudgetWidgetView(entry: entry)
                .containerBackground(.background, for: .widget)
        }
        .configurationDisplayName("Budget")
        .description("What you have left at payday and what you can spend a day.")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryRectangular, .accessoryCircular, .accessoryInline])
    }
}

struct BudgetWidgetView: View {
    let entry: BudgetEntry
    @Environment(\.widgetFamily) private var family

    private let accent = Color(red: 0.137, green: 0.62, blue: 0.42)

    var body: some View {
        if let data = entry.data {
            if entry.date >= data.payday {
                message(L("It's payday"), icon: "party.popper", text: L("Open Budget to start your new period."))
            } else {
                content(data)
            }
        } else {
            message("Budget", icon: "chart.pie", text: L("Open the app once to fill this widget."))
        }
    }

    @ViewBuilder
    private func content(_ data: WidgetData) -> some View {
        let days = data.daysLeft(on: entry.date)
        let daysText = days == 1 ? L("1 day to go") : L("\(days) days to go")
        switch family {
        case .accessoryInline:
            Text(data.perDay.map { L("\($0) a day") } ?? L("\(data.amount) at payday"))
        case .accessoryCircular:
            Gauge(value: data.elapsed(on: entry.date)) {
                Text(L("days"))
            } currentValueLabel: {
                Text("\(days)")
            }
            .gaugeStyle(.accessoryCircular)
        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 1) {
                Text(data.title).font(.caption).foregroundStyle(.secondary)
                Text(data.amount).font(.headline).privacySensitive()
                Text(data.perDay.map { L("\($0) a day") + " · " + daysText } ?? daysText).font(.caption)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        case .systemMedium:
            HStack(alignment: .top, spacing: 18) {
                summary(data, days: daysText)
                VStack(alignment: .leading, spacing: 9) {
                    ForEach(data.budgets.prefix(3)) { budget($0) }
                    if data.budgets.isEmpty {
                        Text(L("Give your categories a budget to see them here."))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        default:
            summary(data, days: daysText)
        }
    }

    private func summary(_ data: WidgetData, days: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(data.title)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
            Text(data.amount)
                .font(.system(size: 26, weight: .bold, design: .rounded))
                .foregroundStyle(data.isShort ? Color.red : Color.primary)
                .minimumScaleFactor(0.5)
                .lineLimit(1)
                .privacySensitive()
            if let perDay = data.perDay {
                Text(L("\(perDay) a day"))
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(accent)
                    .minimumScaleFactor(0.7)
                    .lineLimit(1)
                    .privacySensitive()
            }
            Spacer(minLength: 4)
            Text(days)
                .font(.caption)
                .foregroundStyle(.secondary)
            bar(data.elapsed(on: entry.date), color: accent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func budget(_ item: WidgetData.Budget) -> some View {
        let color = Color(red: item.red, green: item.green, blue: item.blue)
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 5) {
                Image(systemName: item.icon).foregroundStyle(color)
                Text(item.name).lineLimit(1)
                Spacer(minLength: 4)
                Text(item.text)
                    .foregroundStyle(item.isOver ? Color.red : Color.secondary)
                    .lineLimit(1)
                    .privacySensitive()
            }
            .font(.caption2)
            bar(item.fraction, color: item.isOver ? .red : color)
        }
    }

    private func bar(_ fraction: Double, color: Color) -> some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(color.opacity(0.2))
                Capsule().fill(color).frame(width: max(5, geometry.size.width * min(fraction, 1)))
            }
        }
        .frame(height: 5)
    }

    private func message(_ title: String, icon: String, text: String) -> some View {
        Group {
            switch family {
            case .accessoryInline: Text(title)
            case .accessoryCircular: Image(systemName: icon)
            default:
                VStack(alignment: .leading, spacing: 4) {
                    Label(title, systemImage: icon).font(.headline)
                    Text(text).font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            }
        }
    }
}

extension WidgetData {
    /// Made-up numbers for the widget gallery.
    static var example: WidgetData {
        let now = Date.now
        func budget(_ name: String, _ icon: String, _ rgb: (Double, Double, Double), _ text: String, _ fraction: Double) -> Budget {
            Budget(name: name, icon: icon, red: rgb.0, green: rgb.1, blue: rgb.2, text: text, fraction: fraction, isOver: false)
        }
        return WidgetData(title: L("Left at payday"), amount: "€ 240", isShort: false, perDay: "€ 21.50",
                          periodStart: now.addingTimeInterval(-86_400 * 18), payday: now.addingTimeInterval(86_400 * 11),
                          budgets: [budget(L("Groceries"), "cart.fill", (0.2, 0.7, 0.35), L("\("€ 108") left"), 0.7),
                                    budget(L("Dining out"), "fork.knife", (0.95, 0.55, 0.2), L("\("€ 45") left"), 0.5),
                                    budget(L("Leisure"), "star.fill", (0.35, 0.45, 0.95), L("\("€ 80") left"), 0.2)],
                          updated: now)
    }
}
