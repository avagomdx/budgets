import Foundation
import Observation
import OSLog
import SwiftData

/// The last time saving failed, so the app can tell you instead of losing changes silently.
@MainActor
@Observable
final class SaveProblem {
    static let shared = SaveProblem()
    var message: String?
}

extension ModelContext {
    private static let log = Logger(subsystem: "com.anthony.budget", category: "save")

    /// Saves the changes. When that fails, the error is logged and shown in the app.
    func saveOrReport(file: String = #fileID, line: Int = #line) {
        do {
            try save()
            Task { @MainActor in
                HomeAssistant.dataChanged()
                AutoBackup.dataChanged()
            }
        } catch {
            let description = error.localizedDescription
            Self.log.error("Saving failed at \(file, privacy: .public):\(line): \(description, privacy: .public)")
            Task { @MainActor in
                SaveProblem.shared.message = L("Your last change couldn't be saved: \(description)")
            }
        }
    }
}
