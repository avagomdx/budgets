import SwiftUI
import SwiftData

/// What happens after your bank sends you back to Budget: the connection is saved, your payments
/// are imported, and a sheet shows what came in, with "Connect another bank" or "Continue".
@MainActor
@Observable
final class BankConnectFlow {
    static let shared = BankConnectFlow()

    struct Account: Identifiable {
        let id: String
        let name: String
        let balance: Decimal?
    }

    struct Summary {
        let bankName: String
        let accounts: [Account]
        /// Payments from the bank's history added for spending history and suggestions.
        let historyAdded: Int
        let historyFrom: Date?
        /// New payments of this period, added to Transactions → To check.
        let newExpenses: Int
    }

    enum Phase {
        case importing(String)
        case done(Summary)
        case failed(String)
    }

    /// Shown as a sheet while not nil.
    var phase: Phase?
    /// Goes up when you tap Continue: an open bank list closes itself, and the setup wizard
    /// goes to its next step.
    private(set) var continueCount = 0

    func handle(_ url: URL, context: ModelContext) async {
        phase = .importing(BankLink.pendingBankName ?? "your bank")
        do {
            let connection = try await BankLink.handleCallback(url, context: context)
            phase = .importing(connection.bankName)
            // Connected again: the expired connection of the same bank goes.
            let all = (try? context.fetch(FetchDescriptor<BankConnection>())) ?? []
            for old in all where !old.isValid && old.bankName == connection.bankName
                && old.persistentModelID != connection.persistentModelID {
                context.delete(old)
            }
            context.saveOrReport()

            // Banks often give a year or more of payments in the first hour after connecting.
            let before = SpendingHistory.shared.payments.count
            _ = try? await SpendingHistory.shared.fetchLongHistory(context: context)
            let historyAdded = max(0, SpendingHistory.shared.payments.count - before)

            // During the first setup there are no categories or periods yet: payments of this period
            // are imported once setup is done.
            let setupDone = UserDefaults.standard.bool(forKey: RootView.setupKey)
            let newExpenses = setupDone ? await BankSync.syncIfNeeded(context: context, force: true) : 0
            await Money.refreshBankBalance(context: context)
            let balances = Money.accountBalances

            let accounts = (connection.accounts ?? []).map {
                Account(id: $0.uid, name: $0.displayName, balance: balances[$0.uid])
            }
            phase = .done(Summary(bankName: connection.bankName, accounts: accounts, historyAdded: historyAdded,
                                  historyFrom: SpendingHistory.shared.coveredFrom, newExpenses: newExpenses))
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    func connectAnother() {
        phase = nil
    }

    func finish() {
        phase = nil
        continueCount += 1
    }
}

/// The sheet after connecting a bank.
struct BankConnectedSheet: View {
    @State private var flow = BankConnectFlow.shared

    var body: some View {
        VStack(spacing: 0) {
            switch flow.phase {
            case .importing(let bank):
                Spacer()
                ProgressView()
                    .controlSize(.large)
                Text("Connecting \(bank)…")
                    .font(.title3.weight(.semibold))
                    .padding(.top, 16)
                Text("Importing your accounts, balances and payments. This takes a few seconds.")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 32)
                    .padding(.top, 4)
                Spacer()
            case .done(let summary):
                doneView(summary)
            case .failed(let message):
                failedView(message)
            case nil:
                EmptyView()
            }
        }
        .interactiveDismissDisabled()
    }

    private func doneView(_ summary: BankConnectFlow.Summary) -> some View {
        VStack(spacing: 0) {
            List {
                Section {
                    VStack(spacing: 8) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 56))
                            .foregroundStyle(.green)
                        Text("\(summary.bankName) is connected")
                            .font(.title2.weight(.bold))
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .listRowBackground(Color.clear)
                }

                Section("Accounts") {
                    ForEach(summary.accounts) { account in
                        LabeledContent(account.name) {
                            Text(account.balance.map { $0.asCurrency } ?? "No balance")
                                .monospacedDigit()
                        }
                    }
                }

                Section("Imported") {
                    if summary.historyAdded > 0 {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(summary.historyAdded) payments from your history")
                                if let from = summary.historyFrom {
                                    Text("Since \(from.formatted(date: .long, time: .omitted)), for your spending per category and suggested budgets")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        } icon: {
                            Image(systemName: "clock.arrow.circlepath")
                        }
                    }
                    if UserDefaults.standard.bool(forKey: RootView.setupKey) {
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(summary.newExpenses == 1 ? "1 new expense this period"
                                 : "\(summary.newExpenses) new expenses this period")
                            Text(summary.newExpenses > 0
                                 ? "With a category already filled in. Check them in Transactions."
                                 : "From now on, new payments show up when you open Budget.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } icon: {
                        Image(systemName: "list.bullet.rectangle")
                    }
                    }
                    if summary.historyAdded == 0 && !UserDefaults.standard.bool(forKey: RootView.setupKey) {
                        Text("Your payments of this period are imported when you finish the setup.")
                            .foregroundStyle(.secondary)
                    }
                }
            }

            VStack(spacing: 10) {
                Button {
                    flow.finish()
                } label: {
                    Text("Continue").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                Button {
                    flow.connectAnother()
                } label: {
                    Text("Connect another bank").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
            .controlSize(.large)
            .padding()
        }
    }

    private func failedView(_ message: String) -> some View {
        VStack(spacing: 12) {
            Spacer()
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 48))
                .foregroundStyle(.orange)
            Text("The bank wasn't connected")
                .font(.title3.weight(.semibold))
            Text(message)
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 32)
            Spacer()
            Button {
                flow.connectAnother()
            } label: {
                Text("Try again").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .padding(.horizontal)
            Button("Close") { flow.finish() }
                .padding(.bottom)
        }
    }
}
