import Foundation

/// A small JSON file holding one Codable value. Missing or unreadable files never crash the app.
public struct JSONFileStore<Value: Codable & Sendable>: Sendable {
    public enum LoadResult {
        case missing
        case loaded(Value)
        case corrupt(String)
    }

    public let url: URL

    public init(url: URL) { self.url = url }

    public func loadResult() -> LoadResult {
        guard FileManager.default.fileExists(atPath: url.path) else { return .missing }
        do {
            let data = try Data(contentsOf: url)
            return .loaded(try Self.decoder.decode(Value.self, from: data))
        } catch {
            return .corrupt(String(describing: error))
        }
    }

    /// The stored value, or `nil` when the file is missing or unreadable.
    public func load() -> Value? {
        if case .loaded(let value) = loadResult() { return value }
        return nil
    }

    public func save(_ value: Value) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try Self.encoder.encode(value)
        try data.write(to: url, options: .atomic)
    }

    /// Keep a copy of an unreadable file next to it (`settings.json.corrupt`) before it gets overwritten.
    /// Returns the copy's URL when it was made.
    @discardableResult
    public func preserveCorruptFile() -> URL? {
        let backup = url.appendingPathExtension("corrupt")
        try? FileManager.default.removeItem(at: backup)
        do {
            try FileManager.default.copyItem(at: url, to: backup)
            return backup
        } catch {
            return nil
        }
    }

    static var encoder: JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }

    static var decoder: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }
}

/// What the app remembers between launches besides settings.
public struct AppState: Codable, Equatable, Sendable {
    public var lastScanDate: Date?
    /// Bytes that could be freed after the last scan (reduced as items get cleaned).
    public var lastScanCandidateBytes: Int64?
    public var lastScanFreeSpace: Int64?
    /// The last scan saw a running Gradle/Kotlin daemon (Gradle sections were blocked).
    public var lastScanDaemonsRunning: Bool?
    public var lastCleanDate: Date?
    public var lastCleanFreedBytes: Int64?
    public var lastCleanTrashedBytes: Int64?

    public init() {}
}

/// App-only preferences (the scan/cleanup options live in the core `Settings`).
public struct AppPreferences: Codable, Equatable, Sendable {
    /// Keep Decache in the menu bar; closing the main window keeps the app running.
    public var menuBarModeEnabled: Bool = true
    /// Show the Dock icon. Ignored (always shown) when menu-bar mode is off, so the app can't become invisible.
    public var showInDock: Bool = true
    /// Show the free space ("46 GB") next to the menu-bar icon.
    public var showFreeSpaceInMenuBar: Bool = true
    /// The user has picked Trash or delete-right-away on the first-run welcome. Until then nothing can be removed.
    public var hasChosenDeletionMode: Bool = false

    public init() {}

    public enum ActivationPolicy: Equatable, Sendable {
        /// Dock icon + menu bar.
        case regular
        /// Menu bar only.
        case accessory
    }

    public var activationPolicy: ActivationPolicy {
        (showInDock || !menuBarModeEnabled) ? .regular : .accessory
    }

    /// Whether closing the last window quits the app.
    public var terminatesAfterLastWindowClosed: Bool { !menuBarModeEnabled }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AppPreferences()
        menuBarModeEnabled = try c.decodeIfPresent(Bool.self, forKey: .menuBarModeEnabled) ?? d.menuBarModeEnabled
        showInDock = try c.decodeIfPresent(Bool.self, forKey: .showInDock) ?? d.showInDock
        showFreeSpaceInMenuBar = try c.decodeIfPresent(Bool.self, forKey: .showFreeSpaceInMenuBar) ?? d.showFreeSpaceInMenuBar
        hasChosenDeletionMode = try c.decodeIfPresent(Bool.self, forKey: .hasChosenDeletionMode) ?? d.hasChosenDeletionMode
    }
}
