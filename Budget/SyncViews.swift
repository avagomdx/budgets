import SwiftUI
import SwiftData

// MARK: - Over the whole app (you pulled down)

/// Covers the app while it syncs because you asked for it: the app stays visible behind it (softly
/// blurred by `MainView`), with what's happening on top.
struct SyncCover: View {
    @Environment(\.modelContext) private var context
    @State private var progress = SyncProgress.shared

    var body: some View {
        ZStack {
            if progress.isCovering {
                Rectangle()
                    .fill(Color(.systemBackground).opacity(0.6))
                    .ignoresSafeArea()
                    // Nothing behind it can be tapped.
                    .contentShape(Rectangle())
                    .onTapGesture {}
                    .accessibilityHidden(true)
                    .transition(.opacity)
                content
                    .transition(.scale(scale: 0.94).combined(with: .opacity))
            }
        }
        .animation(.smooth(duration: 0.35), value: progress.isCovering)
        .sensoryFeedback(trigger: progress.finishedAt) { _, finished in
            guard finished != nil, progress.isCovering else { return nil }
            return progress.hasProblem ? .warning : .success
        }
    }

    private var content: some View {
        VStack(spacing: 28) {
            Spacer(minLength: 0)
            SyncHeader(progress: progress)
            ViewThatFits(in: .vertical) {
                steps
                ScrollView { steps }
            }
            Spacer(minLength: 0)
            buttons
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 16)
        .frame(maxWidth: 480)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
    }

    private var steps: some View {
        SyncStepList(steps: progress.steps)
            .padding(18)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    }

    @ViewBuilder
    private var buttons: some View {
        if progress.isRunning || progress.steps.isEmpty {
            Button("Continue in the background") { progress.uncover() }
                .font(.subheadline.weight(.medium))
                .frame(minHeight: 44)
        } else if progress.hasProblem {
            HStack(spacing: 12) {
                Button("Close") { progress.uncover() }
                    .buttonStyle(.bordered)
                Button("Try again") { BankSync.syncNow(context: context) }
                    .buttonStyle(.borderedProminent)
            }
            .controlSize(.large)
        } else {
            // It closes by itself; the same height keeps the rest in place.
            Color.clear.frame(height: 44)
        }
    }
}

// MARK: - The small button (the app syncs by itself)

/// Floats above the tab bar while the app syncs by itself. Tap it to see what's happening.
struct SyncButton: View {
    @State private var progress = SyncProgress.shared

    private var text: String {
        progress.isRunning ? L("Syncing · ") + progress.title : progress.title
    }

    var body: some View {
        ZStack {
            if progress.showsButton {
                Button {
                    progress.showsDetails = true
                } label: {
                    HStack(spacing: 10) {
                        SyncRing(progress: progress, size: 20, lineWidth: 3, showsWaves: false)
                        Text(text)
                            .font(.subheadline.weight(.medium))
                            .lineLimit(1)
                            .contentTransition(.opacity)
                        Image(systemName: "chevron.up")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 11)
                    .background(.regularMaterial, in: Capsule())
                    .overlay { Capsule().strokeBorder(Color.primary.opacity(0.08)) }
                    .shadow(color: .black.opacity(0.15), radius: 12, y: 4)
                }
                .buttonStyle(.plain)
                .accessibilityHint("Shows what's happening")
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.smooth(duration: 0.35), value: progress.showsButton)
        .animation(.smooth(duration: 0.25), value: text)
        .padding(.horizontal, 24)
        // Just above the tab bar.
        .padding(.bottom, 62)
    }
}

/// The steps of the running or last sync, after tapping the small button.
struct SyncDetailsView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @State private var progress = SyncProgress.shared

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 24) {
                    SyncHeader(progress: progress, size: 96)
                        .padding(.top, 16)
                    SyncStepList(steps: progress.steps)
                        .padding(18)
                        .background(Color(.secondarySystemGroupedBackground),
                                    in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                    NavigationLink {
                        BankReportView()
                    } label: {
                        HStack {
                            Label("Missing a payment?", systemImage: "magnifyingglass")
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                        .padding(18)
                        .background(Color(.secondarySystemGroupedBackground),
                                    in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                    }
                    .buttonStyle(PressableStyle())
                    if !progress.isRunning {
                        Button("Sync again") {
                            Task { await BankSync.syncIfNeeded(context: context, force: true) }
                        }
                        .buttonStyle(.bordered)
                    }
                    if let finishedAt = progress.finishedAt {
                        Text("Finished at \(finishedAt.formatted(date: .omitted, time: .shortened))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(20)
                .frame(maxWidth: .infinity)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Bank sync")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

// MARK: - Parts

/// The animated ring with what's happening now under it.
private struct SyncHeader: View {
    let progress: SyncProgress
    var size: CGFloat = 132

    var body: some View {
        VStack(spacing: 20) {
            SyncRing(progress: progress, size: size, lineWidth: size / 15, showsWaves: true)
            VStack(spacing: 6) {
                Text(progress.title)
                    .font(.title2.weight(.semibold))
                Text(progress.subtitle.isEmpty ? " " : progress.subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.center)
            .contentTransition(.opacity)
            .animation(.smooth(duration: 0.25), value: progress.title)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Fills up as the steps are done, with a light running around it and waves going out while it's busy.
struct SyncRing: View {
    let progress: SyncProgress
    let size: CGFloat
    let lineWidth: CGFloat
    let showsWaves: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isBusy: Bool { progress.isRunning || progress.steps.isEmpty }

    private var color: Color {
        if isBusy { return .accentColor }
        return progress.hasProblem ? .orange : .green
    }

    private var icon: String {
        if isBusy { return progress.current?.icon ?? "lock.shield.fill" }
        return progress.hasProblem ? "exclamationmark" : "checkmark"
    }

    var body: some View {
        ZStack {
            TimelineView(.animation(minimumInterval: nil, paused: !isBusy || reduceMotion)) { timeline in
                ring(at: timeline.date.timeIntervalSinceReferenceDate)
            }
            if showsWaves || !isBusy {
                Image(systemName: icon)
                    .font(.system(size: size * (showsWaves ? 0.32 : 0.5), weight: .semibold))
                    .foregroundStyle(color)
                    .contentTransition(.symbolEffect(.replace))
            }
        }
        .frame(width: size, height: size)
        .animation(.smooth(duration: 0.4), value: icon)
        .animation(.smooth(duration: 0.4), value: progress.fraction)
        .accessibilityHidden(true)
    }

    private func ring(at time: Double) -> some View {
        ZStack {
            if showsWaves && isBusy && !reduceMotion {
                ForEach(0..<2, id: \.self) { index in
                    let phase = (time / 2.8 + Double(index) / 2).truncatingRemainder(dividingBy: 1)
                    Circle()
                        .stroke(color.opacity(0.35 * (1 - phase)), lineWidth: 2)
                        .scaleEffect(1 + 0.28 * phase)
                }
                .transaction { $0.animation = nil }
            }
            Circle()
                .stroke(color.opacity(0.15), lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: max(0.02, progress.fraction))
                .stroke(color.gradient, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
            if isBusy && !reduceMotion {
                Circle()
                    .trim(from: 0, to: 0.2)
                    .stroke(AngularGradient(colors: [color.opacity(0), color], center: .center,
                                            startAngle: .zero, endAngle: .degrees(72)),
                            style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                    .rotationEffect(.degrees((time * 220).truncatingRemainder(dividingBy: 360)))
                    // The time moves it; an animation would turn it back at every full circle.
                    .transaction { $0.animation = nil }
            }
        }
    }
}

/// Every step with how it went.
struct SyncStepList: View {
    let steps: [SyncProgress.Step]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(steps) { step in
                HStack(alignment: .top, spacing: 12) {
                    stateIcon(step.state)
                        .frame(width: 22, height: 22)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(step.title)
                            .fontWeight(step.state == .running ? .semibold : .regular)
                            .foregroundStyle(step.state == .waiting ? Color.secondary : Color.primary)
                        if !step.detail.isEmpty {
                            Text(step.detail)
                                .font(.caption)
                                .foregroundStyle(step.state == .failed ? Color.orange : Color.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .accessibilityElement(children: .combine)
            }
        }
        .animation(.smooth(duration: 0.3), value: steps)
    }

    @ViewBuilder
    private func stateIcon(_ state: SyncProgress.Step.State) -> some View {
        switch state {
        case .waiting:
            Image(systemName: "circle").foregroundStyle(.tertiary)
                .accessibilityLabel("Not yet")
        case .running:
            ProgressView().controlSize(.small)
        case .done:
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                .accessibilityLabel("Done")
        case .failed:
            Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange)
                .accessibilityLabel("Went wrong")
        }
    }
}
