import Foundation

/// IDEs unpacked by the IntelliJ Platform Gradle plugin, downloaded IDE archives in the module cache,
/// and IDEs downloaded by the plugin verifier. Port of the script's `_ide_list` / `clean_ides`.
public struct GradleIDEScanner: CleanupScanner {
    public let section: SectionID = .gradleIDEs

    public init() {}

    public func scan(_ context: ScanContext) async -> ScanOutput {
        let keep = max(0, context.settings.keepIDEs)
        var items = unpackedIDEs(context, keep: keep)
        items += downloadedArchives(context, keep: keep)
        items += pluginVerifierIDEs(context, keep: keep)
        return ScanOutput(items: items)
    }

    // MARK: IDE families

    /// IDE family for an unpacked folder name, or `nil` if the folder isn't an IDE.
    static func family(of name: String) -> String? {
        func any(_ prefixes: [String]) -> Bool { prefixes.contains { name.hasPrefix($0) } }
        if any(["android-studio-"]) { return "Android Studio" }
        if any(["idea-", "ideaIC-", "ideaIU-", "IC-", "IU-"]) { return "IntelliJ" }
        if any(["rustrover-", "RR-"]) { return "RustRover" }
        // Script glob `pycharm*-*`: pycharm, pycharmPC, pycharm-community… followed by a dash somewhere.
        if name.hasPrefix("pycharm"), name.dropFirst("pycharm".count).contains("-") { return "PyCharm" }
        if any(["PC-", "PY-"]) { return "PyCharm" }
        if any(["goland-", "GO-"]) { return "GoLand" }
        if any(["webstorm-", "WS-"]) { return "WebStorm" }
        if any(["clion-", "CL-"]) { return "CLion" }
        return nil
    }

    // MARK: Unpacked IDEs (caches/<gradle>/transforms/<hash>/transformed/<ide>)

    private struct Unpacked {
        var family: String
        var name: String          // ide folder name = the "version"
        var transform: URL        // transforms/<hash>: the removable unit
        var lastUsed: Date
        var gradleVersion: String
    }

    private func unpackedIDEs(_ context: ScanContext, keep: Int) -> [CleanupItem] {
        let fs = context.fileSystem
        var found: [Unpacked] = []
        for ide in fs.glob(context.paths.gradleHome, "caches/*/transforms/*/transformed/*") where fs.isDirectory(ide) {
            let name = ide.lastPathComponent
            guard let family = Self.family(of: name) else { continue }
            // A folder that merely has an IDE-like name isn't enough: it must look like an unpacked IDE.
            guard fs.exists(ide.appendingPathComponent("product-info.json"))
                    || fs.isDirectory(ide.appendingPathComponent("Contents"))
                    || fs.isDirectory(ide.appendingPathComponent("lib")) else { continue }
            let transform = ide.deletingLastPathComponent().deletingLastPathComponent()
            // "Last used" = newest of the transform folder and the IDE folder.
            let dates = [fs.modificationDate(transform), fs.modificationDate(ide)].compactMap { $0 }
            let gradleVersion = transform.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent
            found.append(Unpacked(family: family, name: name, transform: transform,
                                  lastUsed: dates.max() ?? .distantPast, gradleVersion: gradleVersion))
        }

        // Rank DISTINCT versions (folder names) per family by most recent use. The same version can be
        // unpacked under several Gradle version caches; all its copies share the version's fate.
        var keptNames: Set<String> = []   // "family\tname"
        for family in Set(found.map(\.family)) {
            var newestUse: [String: Date] = [:]
            for e in found where e.family == family {
                newestUse[e.name] = max(newestUse[e.name] ?? .distantPast, e.lastUsed)
            }
            let ranked = newestUse.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            for (name, _) in ranked.prefix(keep) { keptNames.insert("\(family)\t\(name)") }
        }

        // One transform folder could (in theory) hold several IDE folders: emit it once, kept if any is kept.
        found.sort { ($0.family, $1.lastUsed, $0.transform.path) < ($1.family, $0.lastUsed, $1.transform.path) }
        var keptTransforms: Set<String> = []
        for e in found where keptNames.contains("\(e.family)\t\(e.name)") { keptTransforms.insert(e.transform.path) }

        var emitted: Set<String> = []
        var items: [CleanupItem] = []
        for e in found where !emitted.contains(e.transform.path) {
            let isKept = keptTransforms.contains(e.transform.path)
            if isKept, !keptNames.contains("\(e.family)\t\(e.name)") { continue }   // emit under the kept name
            emitted.insert(e.transform.path)
            let used = "used \(Self.ago(context.daysSince(e.lastUsed)))"
            if isKept {
                items.append(.kept(section, path: e.transform, title: e.name,
                                   detail: "kept · \(used) (Gradle \(e.gradleVersion) cache)", lastUsed: e.lastUsed))
            } else {
                items.append(.removal(section, path: e.transform, title: e.name,
                                      detail: "older \(e.family) version · last \(used) (Gradle \(e.gradleVersion) cache)",
                                      risk: .rebuildCost, lastUsed: e.lastUsed))
            }
        }
        return items
    }

    // MARK: Downloaded IDE archives (caches/modules-2/files-2.1/<group>/<artifact>/<version>)

    static let archiveGroups = ["idea", "com.jetbrains.intellij.idea", "com.google.android.studio",
                                "com.jetbrains.intellij.rustrover"]

    private func downloadedArchives(_ context: ScanContext, keep: Int) -> [CleanupItem] {
        let fs = context.fileSystem
        let files = context.paths.gradleHome.appendingPathComponent("caches/modules-2/files-2.1")
        var items: [CleanupItem] = []
        for group in Self.archiveGroups {
            for artifact in fs.childDirectories(files.appendingPathComponent(group)) {
                let versions = newestFirst(fs.childDirectories(artifact), fs)
                for (i, (dir, date)) in versions.enumerated() {
                    let title = "\(artifact.lastPathComponent) \(dir.lastPathComponent)"
                    if i < keep {
                        items.append(.kept(section, path: dir, title: title,
                                           detail: "kept · downloaded IDE archive, one of the newest \(keep)", lastUsed: date))
                    } else {
                        items.append(.removal(section, path: dir, title: title,
                                              detail: "older downloaded IDE archive · \(Self.ago(context.daysSince(date)))",
                                              risk: .rebuildCost, lastUsed: date))
                    }
                }
            }
        }
        return items
    }

    // MARK: Plugin verifier IDEs (~/.pluginVerifier/ides/*)

    private func pluginVerifierIDEs(_ context: ScanContext, keep: Int) -> [CleanupItem] {
        let fs = context.fileSystem
        // Like the script's `*/` glob: directories only, hidden ones skipped.
        let dirs = fs.childDirectories(context.paths.pluginVerifierIDEs).filter { !$0.lastPathComponent.hasPrefix(".") }
        return newestFirst(dirs, fs).enumerated().map { i, entry in
            let (dir, date) = entry
            if i < keep {
                return .kept(section, path: dir, title: dir.lastPathComponent,
                             detail: "kept · plugin verifier IDE, one of the newest \(keep)", lastUsed: date)
            }
            return .removal(section, path: dir, title: dir.lastPathComponent,
                            detail: "older plugin verifier IDE · \(Self.ago(context.daysSince(date)))",
                            risk: .rebuildCost, lastUsed: date)
        }
    }

    // MARK: Helpers

    /// Folders with their modification date, newest first (ties broken by path for stable output).
    private func newestFirst(_ dirs: [URL], _ fs: FileSystem) -> [(URL, Date)] {
        dirs.map { ($0, fs.modificationDate($0) ?? .distantPast) }
            .sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.path < $1.0.path }
    }

    static func ago(_ days: Int) -> String {
        if days <= 0 { return "today" }
        if days == 1 { return "1 day ago" }
        if days >= Int.max / 4 { return "a long time ago" }   // `daysSince(nil)`
        return "\(days) days ago"
    }
}
