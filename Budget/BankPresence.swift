import Foundation
import UIKit

/// Tells the banks that you're using the app right now ("PSU present").
///
/// Without these headers a fetch counts as a background fetch, and many banks allow only about
/// four of those a day. With them, the app can sync every time you open it. Banks want at least
/// your public IP address; the app asks api.ipify.org for it (cached for 10 minutes). If that
/// fails, the app falls back to background fetches, at most once an hour.
@MainActor
enum BankPresence {
    /// Headers sent with every Enable Banking request while you use the app. Empty = background.
    nonisolated(unsafe) static var headers: [String: String] = [:]

    private static var cachedIP: (address: String, at: Date)?
    private static let ipLifetime: TimeInterval = 600

    /// True when the next fetches count as "you're using the app".
    static var isPresent: Bool { !headers.isEmpty }

    /// Fills `headers`. Call when the app becomes active, before syncing.
    static func prepare() async {
        guard let ip = await publicIP() else {
            headers = [:]
            return
        }
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "1"
        let languages = Locale.preferredLanguages.prefix(3).joined(separator: ",")
        headers = [
            "Psu-Ip-Address": ip,
            "Psu-User-Agent": "Budget/\(version) (iPhone; iOS \(UIDevice.current.systemVersion))",
            "Psu-Accept": "application/json",
            "Psu-Accept-Language": languages.isEmpty ? "en" : languages,
        ]
    }

    private static func publicIP() async -> String? {
        if let cachedIP, Date.now.timeIntervalSince(cachedIP.at) < ipLifetime {
            return cachedIP.address
        }
        var request = URLRequest(url: URL(string: "https://api.ipify.org")!)
        request.timeoutInterval = 4
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              isIPAddress(text) else { return nil }
        cachedIP = (text, .now)
        return text
    }

    /// A plain IPv4 or IPv6 address (nothing else may end up in a header).
    nonisolated static func isIPAddress(_ text: String) -> Bool {
        guard !text.isEmpty, text.count <= 45 else { return false }
        if text.contains(":") {
            return text.allSatisfy { $0.isHexDigit || $0 == ":" || $0 == "." }
        }
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 4 && parts.allSatisfy { part in
            guard let number = Int(part), part.count <= 3 else { return false }
            return (0...255).contains(number)
        }
    }
}
