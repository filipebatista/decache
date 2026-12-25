import Foundation

/// The cleanup categories. Each one is implemented by exactly one `Scanner`.
public enum SectionID: String, Codable, CaseIterable, Hashable, Sendable {
    case gradleIDEs
    case gradleVersions
    case kotlinNative
    case jetbrains
    case worktrees
    case projectBuilds
    case packageCaches
    case xcode
    case androidSDK
    case androidDevices
    case iosSimulators
    case docker

    public var title: String {
        switch self {
        case .gradleIDEs: return "IDEs unpacked by Gradle"
        case .gradleVersions: return "Unused Gradle versions"
        case .kotlinNative: return "Kotlin/Native toolchains"
        case .jetbrains: return "JetBrains caches & Toolbox"
        case .worktrees: return "Git worktrees"
        case .projectBuilds: return "Project build output"
        case .packageCaches: return "Package manager caches"
        case .xcode: return "Xcode"
        case .androidSDK: return "Android SDK components"
        case .androidDevices: return "Android emulators & system images"
        case .iosSimulators: return "iOS simulators"
        case .docker: return "Docker"
        }
    }

    /// Sections added after the first release. Settings files written before them don't list them.
    public static let addedLater: Set<SectionID> = [.androidSDK]

    /// Sections that look inside the user's project folders. If those folders can't be read, what they
    /// find (or don't find) says nothing about the disk.
    public var readsProjectFolders: Bool {
        switch self {
        case .projectBuilds, .worktrees, .gradleVersions, .androidSDK, .kotlinNative: return true
        default: return false
        }
    }

    /// Sections that offer what no project uses. A project folder that can't be read may still use it.
    public var judgesByProjectUse: Bool {
        switch self {
        case .gradleVersions, .androidSDK, .kotlinNative: return true
        default: return false
        }
    }

    /// Sections that touch Gradle's caches. They are blocked while a Gradle/Kotlin daemon runs.
    public var needsGradleIdle: Bool {
        switch self {
        case .gradleIDEs, .gradleVersions, .kotlinNative: return true
        default: return false
        }
    }
}

/// What the app should do with an item.
public enum Disposition: String, Codable, Hashable, Sendable {
    /// A cleanup candidate. Shown with a checkbox.
    case remove
    /// Found, but kept by the rules (newest version, active worktree…). Shown for context.
    case keep
    /// Would be removed, but something prevents it right now (e.g. a Gradle daemon is running).
    case blocked
    /// Report-only information (e.g. iOS runtimes, Docker volumes).
    case info
}

/// How bad it is to remove an item.
public enum Risk: String, Codable, Hashable, Sendable, Comparable {
    /// Pure cache; regenerated automatically.
    case none
    /// Re-downloaded or rebuilt on next use (IDEs, toolchains, emulators). Costs time, not data.
    case rebuildCost
    /// Can lose user work (uncommitted changes, images only you have).
    case dataLoss

    private var order: Int { self == .none ? 0 : self == .rebuildCost ? 1 : 2 }
    public static func < (a: Risk, b: Risk) -> Bool { a.order < b.order }
}

/// The concrete operation the executor performs for an item.
public enum ItemAction: Codable, Hashable, Sendable {
    /// Delete a file/folder, or move it to the Trash depending on the deletion mode.
    case deletePath(URL)
    /// Remove a linked git worktree. With Trash mode the folder goes to the Trash and
    /// `git worktree prune` cleans up git's record.
    case removeWorktree(WorktreeRemoval)
    /// Run an external command. Commands can never use the Trash.
    case command(executable: String, arguments: [String])

    public var canUseTrash: Bool {
        switch self {
        case .deletePath, .removeWorktree: return true
        case .command: return false
        }
    }
}

public struct WorktreeRemoval: Codable, Hashable, Sendable {
    public var repository: URL
    public var worktree: URL
    /// Branch checked out in the worktree; `nil` for a detached HEAD.
    public var branch: String?
    public var locked: Bool
    /// `git worktree remove` needs `--force` (uncommitted changes) or `--force --force` (locked).
    public var needsForce: Bool
    /// Delete the branch after removal (only set when the branch is merged and the user asked for it).
    public var deleteBranchAfter: Bool

    public init(repository: URL, worktree: URL, branch: String?, locked: Bool, needsForce: Bool, deleteBranchAfter: Bool = false) {
        self.repository = repository
        self.worktree = worktree
        self.branch = branch
        self.locked = locked
        self.needsForce = needsForce
        self.deleteBranchAfter = deleteBranchAfter
    }

    /// Name of the safety branch created before removing a detached worktree.
    /// The folder name is made a valid branch name ("my wip" → "my-wip"). When the name is taken by
    /// another commit, `GitClient.createBranch` adds a number.
    public var backupBranchName: String {
        var name = String(worktree.lastPathComponent.map { $0.isLetter || $0.isNumber || "._-".contains($0) ? $0 : "-" })
        while name.contains("..") { name = name.replacingOccurrences(of: "..", with: ".") }
        while let c = name.first, ".-".contains(c) { name.removeFirst() }
        while name.hasSuffix(".") || name.hasSuffix(".lock") { name.removeLast(name.hasSuffix(".") ? 1 : 5) }
        return "backup/\(name.isEmpty ? "worktree" : name)"
    }
}

/// One row in the results: a candidate, a kept item, or information.
public struct CleanupItem: Identifiable, Codable, Hashable, Sendable {
    /// Stable across scans, e.g. "projectBuilds:/Users/x/Projects/app/build".
    public var id: String
    public var section: SectionID
    /// Short display name ("ideaIC-2025.2.6", "Pixel_5_API_30", "app/build").
    public var title: String
    /// Why it is (or isn't) a candidate ("unused Gradle 9.3.1", "3 uncommitted files").
    public var detail: String
    /// Allocated size on disk, in bytes. 0 when unknown.
    public var bytes: Int64
    public var disposition: Disposition
    public var risk: Risk
    public var action: ItemAction?
    /// The file/folder the item is about, when there is one (used for Reveal in Finder and de-duplication).
    public var path: URL?
    public var lastUsed: Date?
    /// One plain sentence on what is lost when this goes, shown only when the row is expanded.
    /// `nil` for pure caches.
    public var consequence: String?
    /// Command that recreates what was removed ("pod install"). `nil` when none applies.
    public var rebuildCommand: String?
    /// True when the item can hold the user's own state (emulator data, volumes, editor extensions).
    /// Such an item is never rated better than "review first", whatever its age.
    public var holdsUserState: Bool?
    /// True when "no project uses it" could not be fully checked (a project folder was unreadable).
    /// Such an item is never rated better than "likely safe", so it is not ticked for the user.
    public var usageUnverified: Bool?

    public init(id: String? = nil, section: SectionID, title: String, detail: String, bytes: Int64 = 0,
                disposition: Disposition, risk: Risk = .none, action: ItemAction? = nil,
                path: URL? = nil, lastUsed: Date? = nil,
                consequence: String? = nil, rebuildCommand: String? = nil, holdsUserState: Bool? = nil) {
        self.id = id ?? "\(section.rawValue):\(path?.path ?? title)"
        self.section = section
        self.title = title
        self.detail = detail
        self.bytes = bytes
        self.disposition = disposition
        self.risk = risk
        self.action = action
        self.path = path
        self.lastUsed = lastUsed
        self.consequence = consequence
        self.rebuildCommand = rebuildCommand
        self.holdsUserState = holdsUserState
    }

    /// Candidates are pre-selected unless they can lose data.
    public var selectedByDefault: Bool { disposition == .remove && risk != .dataLoss }

    /// Convenience for the common "delete this folder" candidate.
    public static func removal(_ section: SectionID, path: URL, title: String? = nil, detail: String,
                               bytes: Int64 = 0, risk: Risk = .none, lastUsed: Date? = nil,
                               consequence: String? = nil, rebuildCommand: String? = nil,
                               holdsUserState: Bool? = nil) -> CleanupItem {
        CleanupItem(section: section, title: title ?? path.lastPathComponent, detail: detail, bytes: bytes,
                    disposition: .remove, risk: risk, action: .deletePath(path), path: path, lastUsed: lastUsed,
                    consequence: consequence, rebuildCommand: rebuildCommand, holdsUserState: holdsUserState)
    }

    public static func kept(_ section: SectionID, path: URL?, title: String, detail: String,
                            bytes: Int64 = 0, lastUsed: Date? = nil) -> CleanupItem {
        CleanupItem(section: section, title: title, detail: detail, bytes: bytes,
                    disposition: .keep, path: path, lastUsed: lastUsed)
    }
}

/// What one scanner returns.
public struct ScanOutput: Sendable {
    public var items: [CleanupItem]
    /// Short user-facing messages ("Docker isn't running", "in use: 8.14.3 9.5.0").
    public var notes: [String]
    /// Set when the scanner could not look at all ("Docker isn't running"). The UI shows this instead of a size
    /// or an empty page, so "could not look" is never mistaken for "nothing to clean".
    public var unavailable: String?

    public init(items: [CleanupItem] = [], notes: [String] = [], unavailable: String? = nil) {
        self.items = items
        self.notes = notes
        self.unavailable = unavailable
    }
}
