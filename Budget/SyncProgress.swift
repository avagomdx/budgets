import Foundation
import Observation

/// What the bank sync is doing right now, step by step. Shown over the whole app when you pull
/// down to sync, and as a small button (tap for the steps) when the app syncs by itself.
@MainActor
@Observable
final class SyncProgress {
    static let shared = SyncProgress()

    struct Step: Identifiable, Equatable {
        enum State: Equatable { case waiting, running, done, failed }
        let id: String
        let title: String
        let icon: String
        var detail = ""
        var state = State.waiting
    }

    static let prepareID = "prepare"
    static let sortID = "sort"
    static let balanceID = "balance"
    static let fixedCostsID = "fixed-costs"

    private(set) var steps: [Step] = []
    private(set) var isRunning = false
    private(set) var finishedAt: Date?
    /// New payments and incoming money found by the last sync.
    private(set) var added = 0
    /// The whole app is covered: you pulled down to sync.
    private(set) var isCovering = false
    /// The small button is on screen: the app syncs by itself (or just did).
    private(set) var showsButton = false
    /// The steps as a sheet, after tapping the button.
    var showsDetails = false

    @ObservationIgnored private var hideTask: Task<Void, Never>?

    init() {}

    // MARK: What's shown

    var current: Step? { steps.first { $0.state == .running } }
    var hasProblem: Bool { steps.contains { $0.state == .failed } }

    /// How far it is, from 0 to 1. A running step counts for half.
    var fraction: Double {
        guard !steps.isEmpty else { return 0 }
        guard isRunning else { return 1 }
        let done = steps.reduce(0.0) { total, step in
            switch step.state {
            case .done, .failed: return total + 1
            case .running: return total + 0.5
            case .waiting: return total
            }
        }
        return done / Double(steps.count)
    }

    var title: String {
        if isRunning || steps.isEmpty { return current?.title ?? L("Connecting") }
        if hasProblem { return L("Not everything was synced") }
        return added == 0 ? L("Everything is up to date") : Self.countText(added)
    }

    var subtitle: String {
        if isRunning || steps.isEmpty { return current?.detail ?? "" }
        if hasProblem { return added == 0 ? L("See below what went wrong.") : Self.countText(added) + L(". See below what went wrong.") }
        return added == 0 ? L("No new payments.") : L("You find them in Transactions.")
    }

    static func countText(_ count: Int) -> String {
        count == 1 ? L("1 new payment to check") : L("\(count) new payments to check")
    }

    // MARK: Showing and hiding

    /// Covers the app (you pulled down). Also takes over a sync that was already running.
    func cover() {
        hideTask?.cancel()
        if !isRunning { steps = [] }
        showsButton = false
        isCovering = true
    }

    /// Gives the app back. A sync that's still running goes on, with the small button on screen.
    func uncover() {
        hideTask?.cancel()
        isCovering = false
        showsButton = isRunning
    }

    private func hide(after seconds: Double) {
        hideTask?.cancel()
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.isCovering = false
            self?.showsButton = false
        }
    }

    // MARK: Steps

    func start(banks: [(id: String, name: String)], checksFixedCosts: Bool) {
        hideTask?.cancel()
        var items = [Step(id: Self.prepareID, title: L("Connecting"), icon: "lock.shield.fill",
                          detail: L("Setting up a secure connection"))]
        items += banks.map { Step(id: $0.id, title: $0.name.isEmpty ? L("Bank") : $0.name, icon: "building.columns.fill") }
        items.append(Step(id: Self.sortID, title: L("Sorting payments"), icon: "tray.full.fill"))
        items.append(Step(id: Self.balanceID, title: L("Updating balances"), icon: "eurosign.circle.fill"))
        if checksFixedCosts {
            items.append(Step(id: Self.fixedCostsID, title: L("Checking fixed costs"), icon: "calendar.badge.checkmark"))
        }
        steps = items
        added = 0
        finishedAt = nil
        isRunning = true
        showsButton = !isCovering
        begin(Self.prepareID, detail: items[0].detail)
    }

    func begin(_ id: String, detail: String = "") {
        update(id, .running, detail)
    }

    func complete(_ id: String, detail: String = "") {
        update(id, .done, detail)
    }

    func fail(_ id: String, detail: String) {
        update(id, .failed, detail)
    }

    private func update(_ id: String, _ state: Step.State, _ detail: String) {
        guard let index = steps.firstIndex(where: { $0.id == id }) else { return }
        steps[index].state = state
        steps[index].detail = detail
    }

    /// Done. The cover goes away by itself, unless something went wrong: then you close it.
    func finish(added: Int) {
        self.added = added
        isRunning = false
        finishedAt = .now
        if isCovering {
            if !hasProblem { hide(after: 1.8) }
        } else {
            hide(after: hasProblem ? 8 : 3)
        }
    }

    /// Stopped by an error. It's noted at the step it stopped at, unless a bank already shows it.
    func stop(_ error: Error) {
        let message = Self.explain(error)
        for step in steps where step.state == .running {
            fail(step.id, detail: message)
        }
        if !hasProblem, let next = steps.first(where: { $0.state == .waiting }) {
            fail(next.id, detail: message)
        }
        finish(added: 0)
    }

    // MARK: Following the banks

    /// Follows `BankLink.fetchTransactions`: one step per bank.
    func follow(_ event: BankFetchEvent) {
        switch event {
        case .account(let bankID, let name, let index, let count):
            begin(bankID, detail: count > 1 ? L("\(name) (\(index) of \(count))") : name)
        case .bank(let bankID, let payments, let error):
            if let error {
                fail(bankID, detail: Self.explain(error))
            } else {
                complete(bankID, detail: payments == 1 ? L("1 payment received") : L("\(payments) payments received"))
            }
        }
    }

    /// An error in words you can do something with.
    static func explain(_ error: Error) -> String {
        if let error = error as? URLError {
            switch error.code {
            case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed:
                return L("No internet connection.")
            case .timedOut:
                return L("The bank took too long to answer. Try again later.")
            default:
                return error.localizedDescription
            }
        }
        if case BankError.http(let status, _) = error {
            switch status {
            case 429: return L("The bank doesn't allow more updates right now. Try again later.")
            case 401, 403: return L("The bank didn't give access. You may have to connect it again in Settings → Bank connections.")
            case 500...: return L("The bank has a problem right now. Try again later.")
            default: break
            }
        }
        return String(error.localizedDescription.prefix(200))
    }
}

/// What happens while payments are fetched, bank by bank.
enum BankFetchEvent {
    case account(bankID: String, name: String, index: Int, count: Int)
    case bank(bankID: String, payments: Int, error: Error?)
}
