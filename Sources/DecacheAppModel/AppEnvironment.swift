import Foundation
import DecacheCore

/// Where the app keeps its files.
public enum AppPaths {
    /// `~/Library/Application Support/Decache`
    public static func applicationSupport(home: URL) -> URL {
        home.appendingPathComponent("Library/Application Support/Decache", isDirectory: true)
    }

    /// `~/Library/Application Support/Decache/settings.json`
    public static func settingsFile(home: URL) -> URL {
        applicationSupport(home: home).appendingPathComponent("settings.json")
    }

    /// `~/Library/Application Support/Decache/preferences.json` (app-only preferences).
    public static func preferencesFile(home: URL) -> URL {
        applicationSupport(home: home).appendingPathComponent("preferences.json")
    }

    /// `~/Library/Application Support/Decache/state.json` (last scan / last clean).
    public static func stateFile(home: URL) -> URL {
        applicationSupport(home: home).appendingPathComponent("state.json")
    }

    /// `~/Library/Logs/Decache/history.log`
    public static func historyLog(home: URL) -> URL {
        home.appendingPathComponent("Library/Logs/Decache/history.log")
    }

    /// `~/.Trash`
    public static func trash(home: URL) -> URL {
        home.appendingPathComponent(".Trash", isDirectory: true)
    }

    /// "~/Projects" for a folder inside `home`, the absolute path otherwise.
    public static func tildePath(_ url: URL, home: URL) -> String {
        let path = url.standardizedFileURL.path
        let homePath = home.standardizedFileURL.path
        if path == homePath { return "~" }
        if path.hasPrefix(homePath + "/") { return "~" + path.dropFirst(homePath.count) }
        return path
    }
}

/// Everything `AppModel` depends on. `live()` for the app; tests inject temp files and fakes.
public struct AppEnvironment: Sendable {
    public var services: EngineServices
    public var home: URL
    public var settingsURL: URL
    public var preferencesURL: URL
    public var stateURL: URL
    public var historyURL: URL
    public var now: @Sendable () -> Date
    public init(services: EngineServices, home: URL, settingsURL: URL, preferencesURL: URL, stateURL: URL,
                historyURL: URL, now: @escaping @Sendable () -> Date = { Date() }) {
        self.services = services
        self.home = home
        self.settingsURL = settingsURL
        self.preferencesURL = preferencesURL
        self.stateURL = stateURL
        self.historyURL = historyURL
        self.now = now
    }

    /// All files under `home`, using the standard macOS locations.
    public static func standard(home: URL, services: EngineServices,
                                now: @escaping @Sendable () -> Date = { Date() }) -> AppEnvironment {
        AppEnvironment(services: services, home: home,
                       settingsURL: AppPaths.settingsFile(home: home),
                       preferencesURL: AppPaths.preferencesFile(home: home),
                       stateURL: AppPaths.stateFile(home: home),
                       historyURL: AppPaths.historyLog(home: home),
                       now: now)
    }

    public static func live() -> AppEnvironment {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return standard(home: home, services: .live(home: home))
    }
}
