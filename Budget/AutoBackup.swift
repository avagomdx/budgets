import CryptoKit
import Foundation
import Observation
import OSLog
import SwiftData
import UIKit

// MARK: - Splitting a backup into parts

/// An automatic backup is a folder of small JSON files instead of one big file, so a change only
/// rewrites the file it's in:
/// - `core.json`: payday, categories, income, fixed costs, rules, goals, planned payments, cash, shop types
/// - `periods-2026.json`: the periods that start in that year
/// - `expenses-2026-05.json`: the payments of that month
/// - `manifest.json`: when it was made and which parts belong to it (written last)
enum BackupParts {
    static let manifestName = "manifest.json"
    static let coreName = "core.json"

    struct Manifest: Codable, Equatable {
        var version: Int
        var createdAt: Date
        /// Part file name → SHA-256 of its contents.
        var parts: [String: String]
    }

    static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }

    static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    private static var calendar: Calendar {
        Calendar(identifier: .gregorian)
    }

    static func periodsName(year: Int) -> String {
        "periods-\(year).json"
    }

    static func expensesName(year: Int, month: Int) -> String {
        String(format: "expenses-%04d-%02d.json", year, month)
    }

    /// Whether a file name is one of the parts (so old parts that are no longer used can be removed).
    static func isPartName(_ name: String) -> Bool {
        name == coreName
            || (name.hasPrefix("periods-") && name.hasSuffix(".json"))
            || (name.hasPrefix("expenses-") && name.hasSuffix(".json"))
    }

    /// The parts of a backup, encoded. The same data always gives the same bytes.
    static func encode(_ backup: BackupFile) throws -> [String: Data] {
        let encoder = encoder
        var core = backup
        core.createdAt = Date(timeIntervalSince1970: 0)  // so the core only changes when its data does
        core.periods = []
        core.expenses = []

        var parts: [String: Data] = [coreName: try encoder.encode(core)]

        let periodsByYear = Dictionary(grouping: backup.periods) { calendar.component(.year, from: $0.startDate) }
        for (year, periods) in periodsByYear {
            parts[periodsName(year: year)] = try encoder.encode(periods)
        }

        let expensesByMonth = Dictionary(grouping: backup.expenses) { expense in
            let month = calendar.dateComponents([.year, .month], from: expense.date)
            return expensesName(year: month.year ?? 0, month: month.month ?? 0)
        }
        for (name, expenses) in expensesByMonth {
            parts[name] = try encoder.encode(expenses)
        }
        return parts
    }

    static func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func manifest(for parts: [String: Data], createdAt: Date) -> Manifest {
        Manifest(version: 1, createdAt: createdAt, parts: parts.mapValues(hash))
    }

    /// What to do to make the folder match `parts`, given the hashes of what's there now.
    static func changes(parts: [String: Data], current: [String: String]) -> (write: [String], remove: [String]) {
        let write = parts.keys.filter { current[$0] != hash(parts[$0]!) }.sorted()
        let remove = current.keys.filter { parts[$0] == nil }.sorted()
        return (write, remove)
    }

    /// Puts a backup back together from its parts.
    static func assemble(manifest: Manifest, read: (String) throws -> Data) throws -> BackupFile {
        let decoder = decoder
        guard manifest.parts[coreName] != nil else { throw BackupError.unreadable }
        var backup = try decoder.decode(BackupFile.self, from: read(coreName))
        backup.createdAt = manifest.createdAt
        backup.periods = []
        backup.expenses = []
        for name in manifest.parts.keys.sorted() {
            if name.hasPrefix("periods-") {
                backup.periods += try decoder.decode([PeriodBackup].self, from: read(name))
            } else if name.hasPrefix("expenses-") {
                backup.expenses += try decoder.decode([ExpenseBackup].self, from: read(name))
            }
        }
        backup.periods.sort { $0.startDate < $1.startDate }
        backup.expenses.sort { $0.date < $1.date }
        return backup
    }

    /// The same short ID for a category every time.
    static func stableID(for id: PersistentIdentifier) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys  // the same order every time
        guard let data = try? encoder.encode(id) else { return UUID().uuidString }
        return String(hash(data).prefix(20))
    }
}

// MARK: - Automatic backup to a folder (iCloud Drive)

/// Keeps a backup in a folder you picked in Files, for example in iCloud Drive. A few seconds
/// after every change it writes the parts that changed (see `BackupParts`). Once a week it also
/// keeps a full copy in Snapshots (the last 4), in case wrong data was backed up.
@MainActor
@Observable
final class AutoBackup {
    static let shared = AutoBackup()

    static let folderName = "Budget backup"
    static let snapshotsName = "Snapshots"
    private static let bookmarkKey = "autoBackupBookmark"
    private static let lastBackupKey = "autoBackupLast"
    private static let lastSnapshotKey = "autoBackupLastSnapshot"
    private static let log = Logger(subsystem: "com.anthony.budget", category: "autobackup")

    private(set) var folderDisplayName: String?
    private(set) var lastBackup: Date?
    private(set) var lastError: String?
    private(set) var isBackingUp = false
    /// The parts written in the last backup (to show that only changes are written).
    private(set) var lastWrittenCount: Int?

    private var pending: Task<Void, Never>?

    var isOn: Bool { UserDefaults.standard.data(forKey: Self.bookmarkKey) != nil }

    private init() {
        lastBackup = UserDefaults.standard.object(forKey: Self.lastBackupKey) as? Date
        if isOn {
            folderDisplayName = (try? resolveFolder())?.lastPathComponent
        }
    }

    // MARK: Choosing the folder

    /// What's in a picked folder.
    enum FolderCheck {
        case empty
        /// It already has a backup, made at that date.
        case hasBackup(Date)
    }

    /// Looks whether a picked folder already has a backup (before it's used).
    func check(folder url: URL) -> FolderCheck {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        if let manifest = try? readManifest(in: backupDirectory(in: url)) {
            return .hasBackup(manifest.createdAt)
        }
        return .empty
    }

    /// Uses the folder from now on. With `backUpNow`, this iPhone's data is written to it right away.
    func use(folder url: URL, backUpNow: Bool) {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        do {
            let bookmark = try url.bookmarkData()
            UserDefaults.standard.set(bookmark, forKey: Self.bookmarkKey)
            folderDisplayName = url.lastPathComponent
            lastError = nil
        } catch {
            lastError = L("This folder can't be used: \(error.localizedDescription)")
            return
        }
        if backUpNow {
            backUp()
        }
    }

    func turnOff() {
        pending?.cancel()
        UserDefaults.standard.removeObject(forKey: Self.bookmarkKey)
        UserDefaults.standard.removeObject(forKey: Self.lastBackupKey)
        folderDisplayName = nil
        lastBackup = nil
        lastError = nil
        lastWrittenCount = nil
    }

    // MARK: Backing up

    /// Call after every saved change: backs up a few seconds later (several changes in a row = one backup).
    static func dataChanged() {
        shared.schedule()
    }

    private func schedule() {
        guard isOn else { return }
        pending?.cancel()
        pending = Task {
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            backUp()
        }
    }

    /// When the app goes to the background: write a waiting backup now instead of later.
    func flush() {
        guard let task = pending else { return }
        task.cancel()
        pending = nil
        let background = UIApplication.shared.beginBackgroundTask(withName: "Backup", expirationHandler: nil)
        backUp()
        UIApplication.shared.endBackgroundTask(background)
    }

    /// Writes the parts that changed. Returns what went wrong, or nil.
    @discardableResult
    func backUp(context: ModelContext? = nil) -> String? {
        guard isOn else { return nil }
        // Never back up a store that didn't open, an unfinished setup or no data at all:
        // that would replace a good backup with an empty one (for example right after Reset).
        guard StoreSafety.openError == nil,
              UserDefaults.standard.bool(forKey: RootView.setupKey) else { return nil }
        let context = context ?? BudgetApp.container.mainContext
        let backup = BackupManager.makeBackup(context: context, stableIDs: true)
        guard !backup.categories.isEmpty || !backup.periods.isEmpty else { return nil }

        isBackingUp = true
        defer { isBackingUp = false }
        do {
            let written = try write(backup)
            lastWrittenCount = written
            lastBackup = .now
            UserDefaults.standard.set(lastBackup, forKey: Self.lastBackupKey)
            lastError = nil
            return nil
        } catch {
            let message = error.localizedDescription
            Self.log.error("Automatic backup failed: \(message, privacy: .public)")
            lastError = message
            return message
        }
    }

    /// Writes the changed parts and returns how many were written.
    private func write(_ backup: BackupFile) throws -> Int {
        let folder = try resolveFolder()
        let accessing = folder.startAccessingSecurityScopedResource()
        defer { if accessing { folder.stopAccessingSecurityScopedResource() } }

        let directory = backupDirectory(in: folder)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let parts = try BackupParts.encode(backup)
        // What's in the folder now. A part that is missing (deleted, or another backup) is written again.
        var current = (try? readManifest(in: directory))?.parts ?? [:]
        for name in Array(current.keys) where !exists(directory.appendingPathComponent(name)) {
            current[name] = nil
        }
        for name in existingPartNames(in: directory) where current[name] == nil {
            current[name] = "?"  // a part that isn't in the manifest: overwrite or remove it
        }

        let changes = BackupParts.changes(parts: parts, current: current)
        for name in changes.write {
            try coordinatedWrite(parts[name]!, to: directory.appendingPathComponent(name))
        }
        if !changes.write.isEmpty || !changes.remove.isEmpty || current.isEmpty {
            let manifest = BackupParts.manifest(for: parts, createdAt: .now)
            try coordinatedWrite(try BackupParts.encoder.encode(manifest),
                                 to: directory.appendingPathComponent(BackupParts.manifestName))
        }
        for name in changes.remove {
            coordinatedRemove(directory.appendingPathComponent(name))
        }

        try snapshotIfDue(backup, in: directory)
        return changes.write.count
    }

    /// Once a week a full copy, so a wrong change can't overwrite everything. The last 4 are kept.
    private func snapshotIfDue(_ backup: BackupFile, in directory: URL) throws {
        let last = UserDefaults.standard.object(forKey: Self.lastSnapshotKey) as? Date ?? .distantPast
        guard Date.now.timeIntervalSince(last) >= 7 * 24 * 3600 else { return }

        let snapshots = directory.appendingPathComponent(Self.snapshotsName)
        try FileManager.default.createDirectory(at: snapshots, withIntermediateDirectories: true)
        var full = backup
        full.createdAt = .now
        let name = "Budget backup \(Date.now.formatted(.iso8601.year().month().day())).json"
        try coordinatedWrite(try BackupParts.encoder.encode(full), to: snapshots.appendingPathComponent(name))
        UserDefaults.standard.set(Date.now, forKey: Self.lastSnapshotKey)

        let files = (try? FileManager.default.contentsOfDirectory(atPath: snapshots.path)) ?? []
        let old = files.filter { $0.hasPrefix("Budget backup ") && $0.hasSuffix(".json") }.sorted().dropLast(4)
        for file in old {
            coordinatedRemove(snapshots.appendingPathComponent(file))
        }
    }

    // MARK: Restoring

    /// The backup in the chosen folder.
    func readBackup() throws -> BackupFile {
        let folder = try resolveFolder()
        let accessing = folder.startAccessingSecurityScopedResource()
        defer { if accessing { folder.stopAccessingSecurityScopedResource() } }
        return try readBackup(in: backupDirectory(in: folder))
    }

    /// The backup in a folder that was just picked (not saved yet).
    func readBackup(folder url: URL) throws -> BackupFile {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        return try readBackup(in: backupDirectory(in: url))
    }

    private func readBackup(in directory: URL) throws -> BackupFile {
        let manifest = try readManifest(in: directory)
        do {
            return try BackupParts.assemble(manifest: manifest) { name in
                try coordinatedRead(directory.appendingPathComponent(name))
            }
        } catch {
            throw BackupError.unreadable
        }
    }

    // MARK: Files

    private func resolveFolder() throws -> URL {
        guard let bookmark = UserDefaults.standard.data(forKey: Self.bookmarkKey) else {
            throw AutoBackupError.noFolder
        }
        var isStale = false
        let url: URL
        do {
            url = try URL(resolvingBookmarkData: bookmark, bookmarkDataIsStale: &isStale)
        } catch {
            throw AutoBackupError.folderGone
        }
        if isStale {
            let accessing = url.startAccessingSecurityScopedResource()
            if let fresh = try? url.bookmarkData() {
                UserDefaults.standard.set(fresh, forKey: Self.bookmarkKey)
            }
            if accessing { url.stopAccessingSecurityScopedResource() }
        }
        return url
    }

    /// The "Budget backup" folder inside the picked folder, or the picked folder itself
    /// when that already is a backup folder.
    private func backupDirectory(in folder: URL) -> URL {
        if folder.lastPathComponent == Self.folderName
            || exists(folder.appendingPathComponent(BackupParts.manifestName)) {
            return folder
        }
        return folder.appendingPathComponent(Self.folderName, isDirectory: true)
    }

    private func readManifest(in directory: URL) throws -> BackupParts.Manifest {
        let data = try coordinatedRead(directory.appendingPathComponent(BackupParts.manifestName))
        return try BackupParts.decoder.decode(BackupParts.Manifest.self, from: data)
    }

    private func existingPartNames(in directory: URL) -> [String] {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return files.map { name in
            // iCloud keeps a placeholder ".name.icloud" for a file that isn't downloaded.
            if name.hasPrefix("."), name.hasSuffix(".icloud") {
                return String(name.dropFirst().dropLast(".icloud".count))
            }
            return name
        }
        .filter(BackupParts.isPartName)
    }

    /// Whether a file is there (also when iCloud has only a placeholder for it on this iPhone).
    private func exists(_ url: URL) -> Bool {
        if FileManager.default.fileExists(atPath: url.path) { return true }
        let placeholder = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).icloud")
        return FileManager.default.fileExists(atPath: placeholder.path)
    }

    private func coordinatedWrite(_ data: Data, to url: URL) throws {
        var coordinationError: NSError?
        var writeError: Error?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &coordinationError) { url in
            do {
                try data.write(to: url, options: .atomic)
            } catch {
                writeError = error
            }
        }
        if let error = coordinationError ?? writeError {
            throw error
        }
    }

    private func coordinatedRead(_ url: URL) throws -> Data {
        // Asks iCloud to download the file if this iPhone only has a placeholder.
        try? FileManager.default.startDownloadingUbiquitousItem(at: url)
        var coordinationError: NSError?
        var result: Result<Data, Error> = .failure(BackupError.unreadable)
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinationError) { url in
            result = Result { try Data(contentsOf: url) }
        }
        if let coordinationError {
            throw coordinationError
        }
        return try result.get()
    }

    private func coordinatedRemove(_ url: URL) {
        var coordinationError: NSError?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forDeleting, error: &coordinationError) { url in
            try? FileManager.default.removeItem(at: url)
        }
    }
}

enum AutoBackupError: LocalizedError {
    case noFolder
    case folderGone

    var errorDescription: String? {
        switch self {
        case .noFolder: return L("Choose a folder for the automatic backup first.")
        case .folderGone: return L("The backup folder can't be found anymore. Choose it again.")
        }
    }
}
