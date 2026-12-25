import Foundation

/// Kotlin/Native toolchains in `~/.konan` and copies unpacked into Gradle transforms.
/// Port of the script's `clean_konan`. Beyond the script: a version that a project names is always kept,
/// however long ago it was unpacked.
public struct KotlinNativeScanner: CleanupScanner {
    public let section: SectionID = .kotlinNative

    public let rescansBeforeRemoval = true

    public init() {}

    static let prefix = "kotlin-native-prebuilt-"

    private struct Entry {
        var path: URL          // removable unit: the ~/.konan folder or transforms/<hash>
        var folderName: String // kotlin-native-prebuilt-…
        var version: String
        var date: Date
        var gradleVersion: String?
    }

    public func scan(_ context: ScanContext) async -> ScanOutput {
        let fs = context.fileSystem
        var entries: [Entry] = []

        for dir in fs.childDirectories(context.paths.konanHome) where dir.lastPathComponent.hasPrefix(Self.prefix) {
            entries.append(Entry(path: dir, folderName: dir.lastPathComponent, version: Self.version(of: dir.lastPathComponent),
                                 date: fs.modificationDate(dir) ?? .distantPast, gradleVersion: nil))
        }
        for dir in fs.glob(context.paths.gradleHome, "caches/*/transforms/*/transformed/extracted/\(Self.prefix)*")
            where fs.isDirectory(dir) {
            // extracted → transformed → <hash>
            let transform = dir.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            let gradleVersion = transform.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent
            // Like the script, the transform folder's date is what counts for these copies.
            entries.append(Entry(path: transform, folderName: dir.lastPathComponent, version: Self.version(of: dir.lastPathComponent),
                                 date: fs.modificationDate(transform) ?? .distantPast, gradleVersion: gradleVersion))
        }
        guard !entries.isEmpty else { return ScanOutput() }

        var projectVersions: Set<String> = []
        for root in context.projectRoots {
            for file in ProjectDiscovery.buildFiles(under: root, fs) {
                projectVersions.formUnion(Self.kotlinVersions(inBuildFile: fs.readText(file) ?? ""))
            }
        }

        // Newest first; keep the first N distinct versions, with all their copies.
        entries.sort { $0.date != $1.date ? $0.date > $1.date : $0.path.path < $1.path.path }
        var keptVersions: [String] = []
        for e in entries where !keptVersions.contains(e.version) && keptVersions.count < max(0, context.settings.keepKotlinNative) {
            keptVersions.append(e.version)
        }

        for e in entries where !keptVersions.contains(e.version) && Self.isUsed(e.version, by: projectVersions) {
            keptVersions.append(e.version)
        }

        var emitted: Set<String> = []
        var items: [CleanupItem] = []
        for e in entries where emitted.insert(e.path.path).inserted {
            let location = e.gradleVersion.map { " · Gradle \($0) transforms copy" } ?? ""
            if keptVersions.contains(e.version) {
                items.append(.kept(section, path: e.path, title: e.folderName,
                                   detail: "kept · Kotlin/Native \(e.version)\(location)"
                                       + (Self.isUsed(e.version, by: projectVersions) ? " · a project uses it" : ""),
                                   lastUsed: e.date))
            } else {
                items.append(.removal(section, path: e.path, title: e.folderName,
                                      detail: "Kotlin/Native \(e.version)\(location)", risk: .rebuildCost, lastUsed: e.date))
            }
        }
        let note = keptVersions.isEmpty ? [] : ["Keeping versions: " + keptVersions.joined(separator: ", ")]
        return ScanOutput(items: items, notes: note)
    }

    // MARK: Kotlin versions named by projects

    private static func regex(_ pattern: String) -> NSRegularExpression {
        try! NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
    }

    private static let versionPatterns = [
        // kotlin = "2.1.20" · kotlin_version = '2.1.20' · kotlinVersion=2.1.20 · kotlin.native.version=2.1.20
        regex(#"kotlin[-_.A-Za-z]*\s*=\s*["']?(\d+\.\d+\.\d+[0-9A-Za-z.\-]*)"#),
        // kotlin("multiplatform") version "2.1.20" · { id = "org.jetbrains.kotlin.multiplatform", version = "2.1.20" }
        regex(#"kotlin[^\n]*?version\s*[=(]?\s*["'](\d+\.\d+\.\d+[0-9A-Za-z.\-]*)"#),
        // org.jetbrains.kotlin:kotlin-gradle-plugin:2.1.20
        regex(#"kotlin-gradle-plugin:(\d+\.\d+\.\d+[0-9A-Za-z.\-]*)"#),
    ]

    /// Kotlin versions a build file names. Matches loosely (a `kotlinx-…` library version may slip in):
    /// an extra match can only keep a toolchain, never remove one.
    static func kotlinVersions(inBuildFile text: String) -> Set<String> {
        let ns = text as NSString
        let range = NSRange(location: 0, length: ns.length)
        return Set(versionPatterns.flatMap { $0.matches(in: text, range: range).map { ns.substring(with: $0.range(at: 1)) } })
    }

    /// "2.2.21-titan-208" is a build of 2.2.21.
    static func isUsed(_ version: String, by projectVersions: Set<String>) -> Bool {
        projectVersions.contains { version == $0 || version.hasPrefix($0 + "-") }
    }

    private static let osArchPrefix = try! NSRegularExpression(pattern: "^kotlin-native-prebuilt-[a-z]+-[a-z0-9_]+-")

    /// Strip the `kotlin-native-prebuilt-<os>-<arch>-` prefix:
    /// `kotlin-native-prebuilt-macos-aarch64-2.2.21-titan-208` → `2.2.21-titan-208`.
    /// The os/arch parts can't contain `-` or `.`, so the match stops right before the version
    /// (the first script version wrongly produced "208" for titan builds).
    static func version(of folderName: String) -> String {
        let ns = folderName as NSString
        guard let m = osArchPrefix.firstMatch(in: folderName, range: NSRange(location: 0, length: ns.length)) else {
            return folderName
        }
        return ns.substring(from: m.range.upperBound)
    }
}
