import Foundation

public enum DeletionMode: String, Codable, CaseIterable, Hashable, Sendable {
    /// Remove right away; space is freed immediately.
    case delete
    /// Move to the Trash; recoverable, space is freed when the Trash is emptied.
    case trash
}

public enum DockerMode: String, Codable, CaseIterable, Hashable, Sendable {
    /// Only report `docker system df`.
    case reportOnly
    /// Build cache + dangling (untagged) images.
    case safe
    /// Also stopped containers and every image no running container uses. Volumes are never touched.
    case all
}

/// User-tunable behaviour. Mirrors the script's flags and environment variables.
public struct Settings: Codable, Hashable, Sendable {
    /// Folders that contain projects. `~` is expanded against the scan's home directory.
    public var projectRoots: [String] = ["~/Projects", "~/StudioProjects", "~/AndroidStudioProjects"]
    public var enabledSections: Set<SectionID> = Set(SectionID.allCases)
    /// Every section that existed when the settings were last saved (lets new sections default to on).
    public var knownSections: Set<SectionID> = Set(SectionID.allCases)

    // Keep / idle thresholds
    public var keepIDEs: Int = 2
    public var keepKotlinNative: Int = 2
    public var projectIdleDays: Int = 30
    public var worktreeIdleDays: Int = 7
    public var derivedDataDays: Int = 14
    public var deviceIdleDays: Int = 90

    // Scope switches (script flags)
    /// `--all-builds`: build output in active projects too.
    public var allBuilds: Bool = false
    /// `--sandboxes`: `.intellijPlatform` sandboxes in active projects too.
    public var sandboxes: Bool = false
    /// `--all-worktrees`: every linked worktree, ignoring the safety rules.
    public var allWorktrees: Bool = false
    /// `--delete-branches`: delete the branch of a removed worktree when it is merged.
    public var deleteMergedBranches: Bool = false
    /// `--devices`: stale emulators/simulators and unused system images become candidates (otherwise info only).
    public var cleanDevices: Bool = false
    public var dockerMode: DockerMode = .reportOnly

    // Deletion
    public var deletionMode: DeletionMode = .delete
    /// Per-section override of `deletionMode`.
    public var deletionOverrides: [SectionID: DeletionMode] = [:]

    // App-only
    public var lowSpaceWarningGB: Int = 20
    public var weeklyScan: Bool = false

    public init() {}

    public func deletionMode(for section: SectionID) -> DeletionMode {
        deletionOverrides[section] ?? deletionMode
    }

    /// Project roots as absolute URLs (only the ones that exist are useful; existence is not checked here).
    public func projectRootURLs(home: URL) -> [URL] {
        projectRoots.map { root in
            if root == "~" { return home }
            if root.hasPrefix("~/") { return home.appendingPathComponent(String(root.dropFirst(2))) }
            return URL(fileURLWithPath: root)
        }
    }

    // Tolerate settings files written by older/newer versions: missing keys fall back to defaults.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Settings()
        projectRoots = try c.decodeIfPresent([String].self, forKey: .projectRoots) ?? d.projectRoots
        // Sections are read by name and unknown ones dropped: a file saved by a newer version must not
        // make the whole file unreadable, which would also lose the Trash choice.
        func sectionSet(_ key: CodingKeys) throws -> Set<SectionID>? {
            try c.decodeIfPresent([String].self, forKey: key).map { Set($0.compactMap(SectionID.init(rawValue:))) }
        }
        enabledSections = try sectionSet(.enabledSections) ?? d.enabledSections
        // A section added after the settings file was written is on when every section the file knew was on
        // (the user never narrowed the list); otherwise it stays off until enabled under Settings → Sections.
        // The file records the sections it knew, so a later "off" sticks.
        let known = try sectionSet(.knownSections)
            ?? Set(SectionID.allCases).subtracting(SectionID.addedLater)
        let fresh = Set(SectionID.allCases).subtracting(known)
        if !fresh.isEmpty, known.isSubset(of: enabledSections) { enabledSections.formUnion(fresh) }
        knownSections = Set(SectionID.allCases)
        keepIDEs = try c.decodeIfPresent(Int.self, forKey: .keepIDEs) ?? d.keepIDEs
        keepKotlinNative = try c.decodeIfPresent(Int.self, forKey: .keepKotlinNative) ?? d.keepKotlinNative
        projectIdleDays = try c.decodeIfPresent(Int.self, forKey: .projectIdleDays) ?? d.projectIdleDays
        worktreeIdleDays = try c.decodeIfPresent(Int.self, forKey: .worktreeIdleDays) ?? d.worktreeIdleDays
        derivedDataDays = try c.decodeIfPresent(Int.self, forKey: .derivedDataDays) ?? d.derivedDataDays
        deviceIdleDays = try c.decodeIfPresent(Int.self, forKey: .deviceIdleDays) ?? d.deviceIdleDays
        allBuilds = try c.decodeIfPresent(Bool.self, forKey: .allBuilds) ?? d.allBuilds
        sandboxes = try c.decodeIfPresent(Bool.self, forKey: .sandboxes) ?? d.sandboxes
        allWorktrees = try c.decodeIfPresent(Bool.self, forKey: .allWorktrees) ?? d.allWorktrees
        deleteMergedBranches = try c.decodeIfPresent(Bool.self, forKey: .deleteMergedBranches) ?? d.deleteMergedBranches
        cleanDevices = try c.decodeIfPresent(Bool.self, forKey: .cleanDevices) ?? d.cleanDevices
        dockerMode = try c.decodeIfPresent(DockerMode.self, forKey: .dockerMode) ?? d.dockerMode
        deletionMode = try c.decodeIfPresent(DeletionMode.self, forKey: .deletionMode) ?? d.deletionMode
        // Stored as a flat list: section, mode, section, mode…
        let overrides = try c.decodeIfPresent([String].self, forKey: .deletionOverrides) ?? []
        for i in stride(from: 0, to: overrides.count - 1, by: 2) {
            if let section = SectionID(rawValue: overrides[i]), let mode = DeletionMode(rawValue: overrides[i + 1]) {
                deletionOverrides[section] = mode
            }
        }
        lowSpaceWarningGB = try c.decodeIfPresent(Int.self, forKey: .lowSpaceWarningGB) ?? d.lowSpaceWarningGB
        weeklyScan = try c.decodeIfPresent(Bool.self, forKey: .weeklyScan) ?? d.weeklyScan
    }
}

/// Well-known locations, resolved from the home directory and the usual environment variables.
/// Tests point `home` at a temporary folder.
public struct Paths: Sendable, Hashable {
    public var home: URL
    public var gradleHome: URL
    public var konanHome: URL
    public var androidSDK: URL
    public var avdHome: URL
    public var pluginVerifierIDEs: URL
    public var jetbrainsCaches: URL
    public var jetbrainsLogs: URL
    /// Android Studio's caches and logs live here.
    public var googleCaches: URL
    public var googleLogs: URL
    public var derivedData: URL
    public var deviceSupport: URL
    public var trash: URL

    public init(home: URL, environment: [String: String] = [:]) {
        func env(_ key: String) -> URL? { environment[key].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) } }
        self.home = home
        gradleHome = env("GRADLE_USER_HOME") ?? home.appendingPathComponent(".gradle")
        konanHome = env("KONAN_DATA_DIR") ?? home.appendingPathComponent(".konan")
        androidSDK = env("ANDROID_HOME") ?? env("ANDROID_SDK_ROOT") ?? home.appendingPathComponent("Library/Android/sdk")
        avdHome = env("ANDROID_AVD_HOME") ?? home.appendingPathComponent(".android/avd")
        pluginVerifierIDEs = home.appendingPathComponent(".pluginVerifier/ides")
        jetbrainsCaches = home.appendingPathComponent("Library/Caches/JetBrains")
        jetbrainsLogs = home.appendingPathComponent("Library/Logs/JetBrains")
        googleCaches = home.appendingPathComponent("Library/Caches/Google")
        googleLogs = home.appendingPathComponent("Library/Logs/Google")
        derivedData = home.appendingPathComponent("Library/Developer/Xcode/DerivedData")
        deviceSupport = home.appendingPathComponent("Library/Developer/Xcode/iOS DeviceSupport")
        trash = home.appendingPathComponent(".Trash")
    }
}
