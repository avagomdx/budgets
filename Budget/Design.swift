import Charts
import SwiftUI

// The small parts every screen shares, so the app looks and moves the same everywhere.

// MARK: - Motion

extension Animation {
    /// For things that change on the screen: amounts, bars, rows that come and go.
    static let budgetChange = Animation.smooth(duration: 0.35)
    /// For things you tap.
    static let budgetTap = Animation.snappy(duration: 0.22)
}

/// Gives a little when you press it.
struct PressableStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.95 : 1)
            .opacity(configuration.isPressed ? 0.75 : 1)
            .animation(.budgetTap, value: configuration.isPressed)
    }
}

/// A small tap you feel.
@MainActor
enum Haptics {
    static func selection() { UISelectionFeedbackGenerator().selectionChanged() }
    static func success() { UINotificationFeedbackGenerator().notificationOccurred(.success) }
    static func light() { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
}

// MARK: - Amounts and bars

/// An amount that counts to its new value when it changes.
struct AmountText: View {
    let amount: Decimal
    var sign = ""

    var body: some View {
        Text(sign + amount.asCurrency)
            .monospacedDigit()
            .contentTransition(.numericText(value: amount.double))
            .animation(.budgetChange, value: amount)
    }
}

/// How much of something is used. Fills up when it appears and moves when it changes.
struct FillBar: View {
    /// 0 to 1; more than 1 stays full.
    let fraction: Double
    var color: Color = .accentColor
    var height: CGFloat = 8
    /// A thin line at this point (0 to 1), like today's place in the period.
    var marker: Double? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown: Double = 0

    private var target: Double { min(max(fraction, 0), 1) }

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(Color(uiColor: .tertiarySystemFill))
                if target > 0 {
                    Capsule()
                        .fill(color.gradient)
                        // Never smaller than a dot, so a little is still something.
                        .frame(width: max(height, geometry.size.width * shown))
                }
                if let marker {
                    Capsule()
                        .fill(Color.primary.opacity(0.65))
                        .frame(width: 2, height: height + 6)
                        .offset(x: min(max(geometry.size.width * marker - 1, 0), geometry.size.width - 2))
                        .frame(height: height)
                }
            }
        }
        .frame(height: height)
        .onAppear {
            if reduceMotion {
                shown = target
            } else {
                withAnimation(.smooth(duration: 0.7).delay(0.1)) { shown = target }
            }
        }
        .onChange(of: target) { _, newValue in
            withAnimation(reduceMotion ? nil : .budgetChange) { shown = newValue }
        }
        .accessibilityElement()
        .accessibilityValue("\(Int((target * 100).rounded())) percent")
    }
}

/// Parts of a whole next to each other, e.g. where your income goes.
struct PartsBar: View {
    struct Part: Identifiable {
        let name: String
        let amount: Decimal
        let color: Color
        var id: String { name }
    }

    let parts: [Part]
    /// The whole; more than the parts together leaves room at the end.
    let total: Decimal

    private var visible: [Part] { parts.filter { $0.amount > 0 } }

    /// Wide enough to see, whatever the amount.
    private func width(of part: Part, sum: Decimal, room: CGFloat) -> CGFloat {
        let gaps = 2 * CGFloat(visible.count)
        return max(3, (room - gaps) * CGFloat(part.amount.fraction(of: sum)))
    }

    var body: some View {
        let sum = max(total, visible.reduce(0) { $0 + $1.amount })
        VStack(alignment: .leading, spacing: 10) {
            GeometryReader { geometry in
                HStack(spacing: 2) {
                    ForEach(visible) { part in
                        Rectangle()
                            .fill(part.color.gradient)
                            .frame(width: width(of: part, sum: sum, room: geometry.size.width))
                    }
                    Spacer(minLength: 0)
                }
                .background(Color(uiColor: .tertiarySystemFill))
                .clipShape(Capsule())
            }
            .frame(height: 14)
            .animation(.budgetChange, value: visible.map(\.amount))

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), alignment: .leading)], alignment: .leading, spacing: 6) {
                ForEach(visible) { part in
                    HStack(spacing: 6) {
                        Circle().fill(part.color).frame(width: 8, height: 8)
                        Text(part.name).foregroundStyle(.secondary)
                        AmountText(amount: part.amount)
                    }
                    .font(.caption)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Rows

/// The big number at the top of a screen: what it's about before how it's made up.
struct AmountHeader: View {
    let title: String
    let amount: Decimal
    var note: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            AmountText(amount: amount)
                .font(.system(size: 36, weight: .bold, design: .rounded))
                .foregroundStyle(amount < 0 ? Color.red : Color.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            if let note {
                Text(note)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}

/// A title with a colored icon in front, as in Settings and Plan.
struct IconLabel: View {
    let title: String
    let icon: String
    let color: Color
    var subtitle: String? = nil

    init(_ title: String, icon: String, color: Color, subtitle: String? = nil) {
        self.title = title
        self.icon = icon
        self.color = color
        self.subtitle = subtitle
    }

    var body: some View {
        HStack(spacing: 12) {
            CategoryIcon(icon: icon, color: color, size: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).foregroundStyle(Color.primary)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

/// A tile with a small title and an amount; several next to each other make a sum.
struct AmountTile: View {
    let title: String
    let icon: String
    let color: Color
    let amount: Decimal
    var sign = ""
    var note: String? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                Image(systemName: icon)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(color)
                    .frame(height: 18)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    AmountText(amount: amount, sign: sign)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.primary)
                    if let note {
                        Text(note)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .lineLimit(1)
                .minimumScaleFactor(0.65)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(10)
            .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}

/// The main button of a form, at the bottom where your thumb is. What scrolls behind it fades out.
struct BottomButton: View {
    let title: String
    var isEnabled = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.headline)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .contentTransition(.numericText())
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
                .padding(.horizontal, 16)
                .foregroundStyle(isEnabled ? Color.white : Color.secondary)
                .background(isEnabled ? Color.accentColor : Color(uiColor: .systemGray4), in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(PressableStyle())
        .disabled(!isEnabled)
        .animation(.budgetTap, value: isEnabled)
        .padding(.horizontal, 16)
        .padding(.top, 20)
        .padding(.bottom, 8)
        .background {
            LinearGradient(colors: [Color(uiColor: .systemGroupedBackground).opacity(0),
                                    Color(uiColor: .systemGroupedBackground).opacity(0.95)],
                           startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.45))
                .ignoresSafeArea()
                .allowsHitTesting(false)
        }
    }
}

// MARK: - "Done" messages

/// A short message at the top of the app after something was saved, so you know it worked.
@MainActor
@Observable
final class Toast {
    static let shared = Toast()

    struct Message: Equatable {
        let text: String
        let icon: String
        let color: Color
        var actionTitle: String?
        let id = UUID()
    }

    private(set) var message: Message?
    @ObservationIgnored private var action: (() -> Void)?
    @ObservationIgnored private var hideTask: Task<Void, Never>?

    func show(_ text: String, icon: String = "checkmark.circle.fill", color: Color = .green,
              actionTitle: String? = nil, action: (() -> Void)? = nil) {
        message = Message(text: text, icon: icon, color: color, actionTitle: actionTitle)
        self.action = action
        hideTask?.cancel()
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(action == nil ? 2.2 : 6))
            guard !Task.isCancelled else { return }
            self?.hide()
        }
    }

    /// Runs what the button in the message does ("Undo"), once.
    func runAction() {
        let run = action
        hide()
        run?()
    }

    func hide() {
        hideTask?.cancel()
        message = nil
        action = nil
    }
}

struct ToastView: View {
    @State private var toast = Toast.shared

    var body: some View {
        ZStack {
            if let message = toast.message {
                HStack(spacing: 8) {
                    Image(systemName: message.icon)
                        .foregroundStyle(message.color)
                    Text(message.text)
                        .lineLimit(1)
                    if let title = message.actionTitle {
                        Button(title) { toast.runAction() }
                            .fontWeight(.semibold)
                            .padding(.leading, 6)
                    }
                }
                .font(.subheadline.weight(.medium))
                .padding(.horizontal, 16)
                .padding(.vertical, 11)
                .background(.regularMaterial, in: Capsule())
                .overlay { Capsule().strokeBorder(Color.primary.opacity(0.08)) }
                .shadow(color: .black.opacity(0.15), radius: 12, y: 4)
                .onTapGesture { toast.hide() }
                .id(message.id)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.spring(duration: 0.4, bounce: 0.25), value: toast.message)
        .padding(.top, 4)
        .padding(.horizontal, 24)
    }
}

extension View {
    /// No amounts next to a chart while they're hidden.
    func privateAxis() -> some View {
        chartYAxis(AppFormat.hidesAmounts ? .hidden : .automatic)
    }
}
