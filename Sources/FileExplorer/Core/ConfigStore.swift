import Combine
import Foundation

/// Per-folder view configuration persisted whenever the user changes a folder's view, sort, or grouping.
struct FolderViewConfig: Codable, Equatable, Sendable {
    var viewMode: ViewMode
    var sortKey: SortKey
    var sortDirection: SortDirection
    var groupBy: GroupKey

    init(
        viewMode: ViewMode = .details,
        sortKey: SortKey = .name,
        sortDirection: SortDirection = .ascending,
        groupBy: GroupKey = .none
    ) {
        self.viewMode = viewMode
        self.sortKey = sortKey
        self.sortDirection = sortDirection
        self.groupBy = groupBy
    }
}

/// Atomic, checksum-verified file store with two redundant backups (`bak1` mirror + `bak2` previous generation).
///
/// Format:
/// - `FECFG01\n` (8-byte magic)
/// - 16 lowercase hex chars of FNV-1a 64-bit payload checksum + `\n` (17 bytes)
/// - Compact UTF-8 JSON payload
///
/// Normal loads only read and verify the primary file. Backups are only touched on corruption or absence.
/// All normal writes encode and flush off the main thread on a serial `.utility` queue.
final class ResilientConfigStore<Value: Codable & Equatable & Sendable>: @unchecked Sendable {
    enum LoadSource: Equatable, Sendable {
        case primary
        case backup1
        case backup2
        case legacyMigration
        case defaultValue
    }

    struct LoadOutcome: Sendable {
        let value: Value
        let source: LoadSource
    }

    private static var magic: [UInt8] { Array("FECFG01\n".utf8) } // 8 bytes
    private static var headerLength: Int { 25 } // 8 magic + 16 hex + 1 newline

    let directory: URL
    let primaryURL: URL
    let backup1URL: URL
    let backup2URL: URL

    private let ioQueue = DispatchQueue(label: "com.fileexplorer.config-io", qos: .utility)
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    private var lastWrittenData: Data?

    static var defaultDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return base.appendingPathComponent("FileExplorer", isDirectory: true)
    }

    init(baseName: String, directory: URL = ResilientConfigStore.defaultDirectory) {
        self.directory = directory
        self.primaryURL = directory.appendingPathComponent("\(baseName).json")
        self.backup1URL = directory.appendingPathComponent("\(baseName).bak1.json")
        self.backup2URL = directory.appendingPathComponent("\(baseName).bak2.json")
    }

    /// Loads from primary; automatically falls back to `bak1`, then `bak2`, then optional legacy migration,
    /// and repairs any damaged primary/backup files.
    func loadWithOutcome(defaultValue: () -> Value, legacyMigration: (() -> Value?)? = nil) -> LoadOutcome {
        if let (value, raw) = readVerified(from: primaryURL) {
            ioQueue.sync { self.lastWrittenData = raw }
            return LoadOutcome(value: value, source: .primary)
        }

        if let (value, raw) = readVerified(from: backup1URL) {
            ioQueue.sync {
                self.lastWrittenData = raw
                self.ensureDirectoryExists()
                try? raw.write(to: self.primaryURL, options: .atomic)
            }
            return LoadOutcome(value: value, source: .backup1)
        }

        if let (value, raw) = readVerified(from: backup2URL) {
            ioQueue.sync {
                self.lastWrittenData = raw
                self.ensureDirectoryExists()
                try? raw.write(to: self.primaryURL, options: .atomic)
                try? raw.write(to: self.backup1URL, options: .atomic)
            }
            return LoadOutcome(value: value, source: .backup2)
        }

        if let migrated = legacyMigration?() {
            saveSync(migrated)
            return LoadOutcome(value: migrated, source: .legacyMigration)
        }

        return LoadOutcome(value: defaultValue(), source: .defaultValue)
    }

    func load(defaultValue: () -> Value, legacyMigration: (() -> Value?)? = nil) -> Value {
        loadWithOutcome(defaultValue: defaultValue, legacyMigration: legacyMigration).value
    }

    /// Encodes and writes asynchronously off the main thread.
    func saveAsync(_ value: Value) {
        ioQueue.async { [self] in
            self.writeLocked(value)
        }
    }

    /// Synchronously writes on the serial I/O queue (used on app termination / test assertions).
    func saveSync(_ value: Value) {
        ioQueue.sync {
            self.writeLocked(value)
        }
    }

    /// Waits for all queued asynchronous writes to finish.
    func waitForPendingWrites() {
        ioQueue.sync {}
    }

    // MARK: - Internals (called on ioQueue or during init)

    private func ensureDirectoryExists() {
        let fm = FileManager.default
        if !fm.fileExists(atPath: directory.path) {
            try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
        }
    }

    private func writeLocked(_ value: Value) {
        guard let envelope = encodeEnvelope(value) else { return }
        if envelope == lastWrittenData { return }

        ensureDirectoryExists()

        // Preserve the previous known-good generation in backup2 before updating primary and backup1.
        let previousGood: Data?
        if let prev = lastWrittenData {
            previousGood = prev
        } else if let (_, existingBak1) = readVerified(from: backup1URL) {
            previousGood = existingBak1
        } else if let (_, existingPrimary) = readVerified(from: primaryURL) {
            previousGood = existingPrimary
        } else {
            previousGood = nil
        }

        if let previousGood, previousGood != envelope {
            try? previousGood.write(to: backup2URL, options: .atomic)
        }

        do {
            try envelope.write(to: primaryURL, options: .atomic)
            try envelope.write(to: backup1URL, options: .atomic)
            lastWrittenData = envelope
        } catch {
            // Best-effort: if primary failed (e.g. transient error), leave lastWrittenData unchanged
            // so the next save retries.
        }
    }

    private func encodeEnvelope(_ value: Value) -> Data? {
        guard let payload = try? encoder.encode(value) else { return nil }
        let hash = Self.fnv1a64(payload)
        let headerString = "FECFG01\n" + Self.hex16(hash) + "\n"
        var out = Data(capacity: Self.headerLength + payload.count)
        out.append(contentsOf: headerString.utf8)
        out.append(payload)
        return out
    }

    private func readVerified(from url: URL) -> (Value, Data)? {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe), !data.isEmpty else {
            return nil
        }

        if data.count >= Self.headerLength, data.starts(with: Self.magic) {
            let newlineIdx = Self.headerLength - 1
            guard data[newlineIdx] == 0x0A else { return nil }
            guard let expectedHash = Self.parseHex16(data[Self.magic.count..<newlineIdx]) else {
                return nil
            }
            let payload = data[Self.headerLength...]
            guard Self.fnv1a64(payload) == expectedHash else {
                return nil
            }
            guard let decoded = try? decoder.decode(Value.self, from: payload) else {
                return nil
            }
            return (decoded, data)
        }

        // Plain JSON fallback (e.g. manually edited config file without envelope header).
        guard let decoded = try? decoder.decode(Value.self, from: data),
              let normalized = encodeEnvelope(decoded) else {
            return nil
        }
        return (decoded, normalized)
    }

    private static func fnv1a64<D: DataProtocol>(_ data: D) -> UInt64 {
        var hash: UInt64 = 0xcbf29ce484222325
        for region in data.regions {
            region.withUnsafeBytes { rawBuffer in
                for byte in rawBuffer {
                    hash ^= UInt64(byte)
                    hash &*= 0x100000001b3
                }
            }
        }
        return hash
    }

    private static func hex16(_ value: UInt64) -> String {
        let s = String(value, radix: 16, uppercase: false)
        if s.count >= 16 { return s }
        return String(repeating: "0", count: 16 - s.count) + s
    }

    private static func parseHex16(_ slice: Data.SubSequence) -> UInt64? {
        guard slice.count == 16 else { return nil }
        var result: UInt64 = 0
        for byte in slice {
            let nibble: UInt64
            switch byte {
            case 0x30...0x39: nibble = UInt64(byte - 0x30)
            case 0x61...0x66: nibble = UInt64(byte - 0x61 + 10)
            case 0x41...0x46: nibble = UInt64(byte - 0x41 + 10)
            default: return nil
            }
            result = (result << 4) | nibble
        }
        return result
    }
}

/// Bridges `ResilientConfigStore<Prefs>` to `PreferencesStoring` with legacy `UserDefaults` migration.
final class ResilientPreferencesStore: PreferencesStoring {
    private let backing: ResilientConfigStore<Prefs>
    private let legacyDefaults: UserDefaults
    private let legacyKey: String

    init(
        directory: URL = ResilientConfigStore<Prefs>.defaultDirectory,
        baseName: String = "config",
        legacyDefaults: UserDefaults = .standard,
        legacyKey: String = "fe.prefs.v1"
    ) {
        self.backing = ResilientConfigStore<Prefs>(baseName: baseName, directory: directory)
        self.legacyDefaults = legacyDefaults
        self.legacyKey = legacyKey
    }

    func load() -> Prefs {
        backing.load(
            defaultValue: { Prefs() },
            legacyMigration: { [legacyDefaults, legacyKey] in
                guard let data = legacyDefaults.data(forKey: legacyKey),
                      let decoded = try? JSONDecoder().decode(Prefs.self, from: data) else {
                    return nil
                }
                return decoded
            }
        )
    }

    func save(_ prefs: Prefs) {
        backing.saveSync(prefs)
    }

    func saveAsync(_ prefs: Prefs) {
        backing.saveAsync(prefs)
    }

    func waitForPendingWrites() {
        backing.waitForPendingWrites()
    }
}

/// Fast, in-memory per-folder view store backed by `ResilientConfigStore` with redundant backups.
///
/// Lookups are O(1) dictionary reads on `@MainActor`. Mutations update memory immediately, notify only
/// windows displaying that folder, and schedule a debounced background save off the main thread.
@MainActor
final class FolderViewStore {
    static let shared = FolderViewStore()

    struct Change: Sendable {
        let path: String
        let orderingChanged: Bool
    }

    let didChange = PassthroughSubject<Change, Never>()

    private var views: [String: FolderViewConfig]
    private let store: ResilientConfigStore<[String: FolderViewConfig]>
    private var saveTask: Task<Void, Never>?

    init(directory: URL = ResilientConfigStore<[String: FolderViewConfig]>.defaultDirectory, baseName: String = "folder-views") {
        let store = ResilientConfigStore<[String: FolderViewConfig]>(baseName: baseName, directory: directory)
        self.store = store
        self.views = store.load(defaultValue: { [:] })
    }

    static func normalize(_ path: String) -> String {
        if path == PathUtils.home || path == "/" { return path }
        var result = path
        while result.count > 1 && result.hasSuffix("/") {
            result.removeLast()
        }
        return result
    }

    func view(for path: String, fallback: FolderViewConfig) -> FolderViewConfig {
        views[Self.normalize(path)] ?? fallback
    }

    func savedView(for path: String) -> FolderViewConfig? {
        views[Self.normalize(path)]
    }

    func update(path: String, fallback: FolderViewConfig, _ mutate: (inout FolderViewConfig) -> Void) {
        let key = Self.normalize(path)
        let current = views[key] ?? fallback
        var updated = current
        mutate(&updated)
        guard updated != current else { return }

        views[key] = updated
        let orderingChanged =
            updated.sortKey != current.sortKey ||
            updated.sortDirection != current.sortDirection ||
            updated.groupBy != current.groupBy ||
            (updated.viewMode == .gallery) != (current.viewMode == .gallery)      // the gallery lists media only
        didChange.send(Change(path: key, orderingChanged: orderingChanged))
        scheduleSave()
    }

    func flush() {
        saveTask?.cancel()
        saveTask = nil
        store.saveSync(views)
    }

    func waitForPendingWrites() {
        store.waitForPendingWrites()
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled, let self else { return }
            self.store.saveAsync(self.views)
        }
    }
}
