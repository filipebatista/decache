import Foundation
import DecacheCore

/// The engine operations the app needs, as closures so tests can swap in fakes.
///
/// The real implementation wraps `Engine` and `Executor`; tests usually build one from an
/// `Engine` with fake scanners and a `TempHome` context (see `init(engine:makeContext:)`).
public struct EngineServices: Sendable {
    public typealias SectionHandler = @Sendable (SectionResult) -> Void
    public typealias EventHandler = @Sendable (ExecutionEvent) -> Void

    /// Scan with the given settings. `nil` sections means "the enabled ones".
    public var scan: @Sendable (_ settings: Settings, _ sections: Set<SectionID>?, _ onSection: @escaping SectionHandler) async -> ScanReport
    /// Execute the given items with the given settings (deletion mode etc.).
    public var execute: @Sendable (_ items: [CleanupItem], _ settings: Settings, _ onEvent: @escaping EventHandler) async -> ExecutionSummary
    /// How many sections a scan of `sections` will report (for "5 of 11 sections").
    public var sectionCount: @Sendable (_ sections: Set<SectionID>) -> Int
    /// Free space on the home volume, in bytes.
    public var freeSpace: @Sendable () -> Int64?
    /// Runs helper commands the app issues itself (e.g. stopping Gradle daemons).
    public var runner: any ProcessRunning

    public init(scan: @escaping @Sendable (Settings, Set<SectionID>?, @escaping SectionHandler) async -> ScanReport,
                execute: @escaping @Sendable ([CleanupItem], Settings, @escaping EventHandler) async -> ExecutionSummary,
                sectionCount: @escaping @Sendable (Set<SectionID>) -> Int,
                freeSpace: @escaping @Sendable () -> Int64?,
                runner: any ProcessRunning) {
        self.scan = scan
        self.execute = execute
        self.sectionCount = sectionCount
        self.freeSpace = freeSpace
        self.runner = runner
    }

    /// Services backed by a real `Engine`/`Executor`. `makeContext` builds the scan context for given settings.
    public init(engine: Engine, makeContext: @escaping @Sendable (Settings) -> ScanContext) {
        let probe = makeContext(Settings())
        self.init(
            scan: { settings, sections, onSection in
                await engine.scan(makeContext(settings), sections: sections, onSection: onSection)
            },
            execute: { items, settings, onEvent in
                await Executor(engine: engine).execute(items, context: makeContext(settings), onEvent: onEvent)
            },
            sectionCount: { wanted in
                engine.scanners.filter { wanted.contains($0.section) }.count
            },
            freeSpace: {
                probe.fileSystem.freeSpace(at: probe.paths.home)
            },
            runner: probe.runner)
    }

    /// The real machine.
    public static func live(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> EngineServices {
        EngineServices(engine: Engine(), makeContext: { Engine.makeContext(settings: $0, home: home) })
    }
}
