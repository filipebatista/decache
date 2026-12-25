import Foundation

/// Everything a scanner may use. Built once per scan by the `Engine`.
public struct ScanContext: Sendable {
    public var settings: Settings
    public var paths: Paths
    public var now: Date
    public var fileSystem: FileSystem
    public var sizes: SizeCalculator
    public var runner: any ProcessRunning
    public var git: GitClient
    /// Set by the engine before scanning. Gradle-cache sections turn candidates into `.blocked` while true.
    public var gradleDaemonsRunning: Bool

    public init(settings: Settings, paths: Paths, now: Date = Date(), runner: any ProcessRunning,
                gradleDaemonsRunning: Bool = false) {
        self.settings = settings
        self.paths = paths
        self.now = now
        self.fileSystem = FileSystem(home: paths.home)
        self.sizes = SizeCalculator()
        self.runner = runner
        self.git = GitClient(runner: runner, fileSystem: fileSystem)
        self.gradleDaemonsRunning = gradleDaemonsRunning
    }

    /// Project roots that exist on disk.
    public var projectRoots: [URL] {
        settings.projectRootURLs(home: paths.home).filter { fileSystem.isDirectory($0) }
    }

    /// Whole days since `date` (a missing date counts as "very long ago").
    public func daysSince(_ date: Date?) -> Int {
        guard let date else { return Int.max / 2 }
        return date.days(until: now)
    }
}

public enum Revalidation: Sendable, Equatable {
    /// Still a valid candidate; go ahead.
    case ok
    /// Already gone; nothing to do.
    case gone
    /// No longer safe/valid (e.g. a worktree got new uncommitted changes since the scan).
    case changed(String)
}

/// One cleanup category. Implementations must be side-effect free in `scan`.
public protocol CleanupScanner: Sendable {
    var section: SectionID { get }

    /// Find candidates, kept items and info for this section.
    /// Items with a `path` and `bytes == 0` are measured by the engine afterwards.
    /// When the task is cancelled, stop soon and return anything: a cancelled scan's results are never used.
    func scan(_ context: ScanContext) async -> ScanOutput

    /// True when only a new scan can tell whether an item is still unused, because that depends on what the
    /// projects name. The executor then scans the section again (once per run) before removing its items.
    var rescansBeforeRemoval: Bool { get }

    /// Re-check an item right before it is removed; the scan may be minutes old.
    func revalidate(_ item: CleanupItem, in context: ScanContext) async -> Revalidation

    /// Called after an item was removed successfully (e.g. tidy up empty parent folders).
    func didRemove(_ item: CleanupItem, in context: ScanContext) async
}

extension CleanupScanner {
    public var rescansBeforeRemoval: Bool { false }

    public func revalidate(_ item: CleanupItem, in context: ScanContext) async -> Revalidation {
        switch item.action {
        case .deletePath(let url)?:
            return context.fileSystem.exists(url) ? .ok : .gone
        case .removeWorktree(let w)?:
            return context.fileSystem.exists(w.worktree) ? .ok : .gone
        default:
            return .ok
        }
    }

    public func didRemove(_ item: CleanupItem, in context: ScanContext) async {}
}
