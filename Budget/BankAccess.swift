import SwiftUI
import SwiftData

/// A bank gives access for a limited time (often 180 days). This warns you before it ends.
@MainActor
enum BankAccess {
    static let warningDays = 7

    /// Connections that ended or end soon, without a newer one to the same bank.
    static func ending(_ connections: [BankConnection], now: Date = .now) -> [BankConnection] {
        let limit = Calendar.current.date(byAdding: .day, value: warningDays, to: now) ?? now
        return connections
            .filter { old in
                old.validUntil < limit && !connections.contains {
                    $0.bankName == old.bankName && $0.validUntil >= limit
                }
            }
            .sorted { $0.validUntil < $1.validUntil }
    }

    static func text(for connection: BankConnection, now: Date = .now) -> String {
        guard connection.validUntil > now else {
            return L("Budget can't get new payments or your balance from \(connection.bankName) any more.")
        }
        let calendar = Calendar.current
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now),
                                           to: calendar.startOfDay(for: connection.validUntil)).day ?? 0
        let when = days <= 0 ? L("today") : (days == 1 ? L("tomorrow") : L("in \(days) days"))
        return L("The access to \(connection.bankName) ends \(when). Connect it again to keep getting your payments.")
    }

    /// Opens the bank's login again.
    static func reconnectURL(_ connection: BankConnection) async throws -> URL {
        try await BankLink.start(bank: ASPSP(name: connection.bankName, country: connection.bankCountry,
                                             maximumConsentValidity: nil, logo: nil))
    }

    /// After connecting a bank again: the old connection goes, and the choices you made for its
    /// accounts (used or not, counted in your money or not) move to the new one.
    static func replaceOld(with connection: BankConnection, context: ModelContext) {
        let all = (try? context.fetch(FetchDescriptor<BankConnection>())) ?? []
        let new = connection.accounts ?? []
        let newIBANs = Set(new.map(\.iban).filter { !$0.isEmpty })
        for old in all where old.bankName == connection.bankName
            && old.persistentModelID != connection.persistentModelID {
            let accounts = old.accounts ?? []
            let isSame = accounts.contains { newIBANs.contains($0.iban) }
            guard isSame || !ending([old]).isEmpty else { continue }  // another login at the same bank stays
            for account in accounts {
                guard let match = new.first(where: { !$0.iban.isEmpty && $0.iban == account.iban })
                    ?? new.first(where: { $0.iban.isEmpty && account.iban.isEmpty && $0.name == account.name }) else { continue }
                match.isEnabled = account.isEnabled
                if Money.excludedAccounts.contains(account.uid) { Money.setExcluded(match.uid, true) }
                // Goals that follow this account keep doing that.
                let oldUID = account.uid
                for goal in (try? context.fetch(FetchDescriptor<SavingsGoal>())) ?? [] where goal.accountUID == oldUID {
                    goal.accountUID = match.uid
                }
            }
            context.delete(old)
        }
        context.saveOrReport()
    }
}

/// On Home when the access to a bank ended or ends soon.
struct BankAccessBanner: View {
    let connection: BankConnection
    @Environment(\.openURL) private var openURL
    @State private var isOpening = false
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(connection.isValid ? "Connect \(connection.bankName) again soon" : "\(connection.bankName) is disconnected",
                  systemImage: "building.columns.fill")
                .font(.headline)
                .foregroundStyle(connection.isValid ? Color.orange : Color.red)
            Text(problem ?? BankAccess.text(for: connection))
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Button {
                isOpening = true
                Task {
                    do {
                        openURL(try await BankAccess.reconnectURL(connection))
                    } catch {
                        problem = error.localizedDescription
                    }
                    isOpening = false
                }
            } label: {
                if isOpening { ProgressView() } else { Text("Connect again") }
            }
            .buttonStyle(.borderedProminent)
            .disabled(isOpening)
        }
        .padding(.vertical, 4)
    }
}
