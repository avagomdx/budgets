import Foundation
import SwiftUI

/// Checks the AltStore source (apps.json) for a newer version of Budget, so Home can show it.
/// The app can't update itself; the banner opens Budget in AltStore Classic, where you tap Update.
@MainActor
@Observable
final class AppUpdates {
    static let shared = AppUpdates()

    static let sourceURL = URL(string: "https://raw.githubusercontent.com/avagomdx/budgets/main/apps.json")!
    static let bundleID = "com.anthony.budget"
    /// Opens Budget's page in AltStore Classic (not PAL, which can't install it).
    static let altStoreURL = URL(string: "altstore-classic://viewApp?bundleID=com.anthony.budget")!
    /// If AltStore Classic doesn't open: the install page, which adds the source.
    static let fallbackURL = URL(string: "https://avagomdx.github.io/budgets/install.html")!

    /// "Later" hides the banner until this moment (seconds since 1970).
    private static let hiddenUntilKey = "updateHiddenUntil"
    private static let laterDuration: TimeInterval = 86_400
    private static let checkEvery: TimeInterval = 3600

    struct Available: Equatable {
        let version: String
        let notes: String
    }

    /// A newer version than the one installed, unless you tapped "Later" in the last 24 hours.
    private(set) var available: Available?
    /// Why the last check failed, if it did.
    private(set) var lastError: String?
    private var lastCheck: Date?

    static var installedVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
    }

    /// `force` (pulling down on Home, "Check for updates") checks right away and shows the banner
    /// again, also after "Later".
    func check(force: Bool = false) async {
        if force {
            forgetLater()
        }
        if !force, let lastCheck, Date.now.timeIntervalSince(lastCheck) < Self.checkEvery { return }
        lastCheck = .now
        var request = URLRequest(url: Self.sourceURL)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 10
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let latest = Self.latest(in: data) else {
            lastError = L("Couldn't check for updates. Check your internet and try again.")
            return
        }
        lastError = nil
        if Self.isNewer(latest.version, than: Self.installedVersion), !Self.isHidden {
            available = latest
        } else {
            available = nil
        }
    }

    private static var isHidden: Bool {
        Date.now.timeIntervalSince1970 < UserDefaults.standard.double(forKey: hiddenUntilKey)
    }

    /// Undoes "Later".
    func forgetLater() {
        UserDefaults.standard.removeObject(forKey: Self.hiddenUntilKey)
    }

    /// Hides the banner for a day. Pulling down on Home shows it again.
    func later() {
        UserDefaults.standard.set(Date.now.timeIntervalSince1970 + Self.laterDuration, forKey: Self.hiddenUntilKey)
        available = nil
    }

    // MARK: Pure helpers (tested)

    /// The newest version of Budget in an AltStore source.
    nonisolated static func latest(in data: Data) -> Available? {
        struct Source: Decodable {
            struct App: Decodable {
                struct Version: Decodable {
                    let version: String
                    let localizedDescription: String?
                }
                let bundleIdentifier: String
                let versions: [Version]?
            }
            let apps: [App]
        }
        guard let source = try? JSONDecoder().decode(Source.self, from: data),
              let app = source.apps.first(where: { $0.bundleIdentifier == bundleID }),
              let newest = (app.versions ?? []).max(by: { isNewer($1.version, than: $0.version) }) else { return nil }
        return Available(version: newest.version, notes: newest.localizedDescription ?? "")
    }

    /// "1.10.0" is newer than "1.9.3"; "1.8" equals "1.8.0".
    nonisolated static func isNewer(_ version: String, than other: String) -> Bool {
        func parts(_ text: String) -> [Int] {
            let numbers = text.split(separator: ".").map { Int($0.filter(\.isNumber)) ?? 0 }
            return numbers + Array(repeating: 0, count: max(0, 3 - numbers.count))
        }
        let lhs = parts(version)
        let rhs = parts(other)
        for (a, b) in zip(lhs, rhs) where a != b {
            return a > b
        }
        return lhs.count > rhs.count && lhs.dropFirst(rhs.count).contains { $0 > 0 }
    }
}

/// "Version 1.8.2 is available", shown at the top of Home.
struct UpdateBanner: View {
    let update: AppUpdates.Available
    @Environment(\.openURL) private var openURL

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                Label("Version \(update.version) is available", systemImage: "arrow.down.app.fill")
                    .font(.headline)
                    .foregroundStyle(Color.accentColor)
                if !update.notes.isEmpty {
                    Text(update.notes)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Text("You have \(AppUpdates.installedVersion).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 2)

            Button {
                openURL(AppUpdates.altStoreURL) { opened in
                    if !opened { openURL(AppUpdates.fallbackURL) }
                }
            } label: {
                Label("Update in AltStore", systemImage: "arrow.up.forward.app")
                    .fontWeight(.semibold)
            }
            Button("Later") {
                AppUpdates.shared.later()
            }
            .foregroundStyle(.secondary)
        } footer: {
            Text("In AltStore, tap Update next to Budget. Your data stays.")
        }
    }
}
