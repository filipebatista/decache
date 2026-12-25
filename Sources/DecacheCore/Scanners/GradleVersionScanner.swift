import Foundation

/// Gradle versions (caches, wrapper distributions, daemon logs) that no project's wrapper uses.
/// Port of the script's `clean_gradle_versions`.
public struct GradleVersionScanner: CleanupScanner {
    public let section: SectionID = .gradleVersions

    public let rescansBeforeRemoval = true

    public init() {}

    /// Folders not descended into while looking for wrapper files.
    static let prunedDirectories: Set<String> = ["node_modules", "build", ".git"]
    static let maxDepth = 6

    public func scan(_ context: ScanContext) async -> ScanOutput {
        let fs = context.fileSystem
        var used: Set<String> = []
        for root in context.projectRoots {
            for file in Self.wrapperFiles(under: root, fs) {
                used.formUnion(Self.versions(inWrapperProperties: fs.readText(file) ?? ""))
            }
        }
        // Without any wrapper file we can't tell what is in use: removing everything would be wrong.
        guard !used.isEmpty else {
            return ScanOutput(notes: ["No gradle-wrapper.properties found in your project folders — skipped for safety"])
        }
        let sortedUsed = used.sorted { $0.compare($1, options: .numeric) == .orderedAscending }
        var items: [CleanupItem] = []
        let gradle = context.paths.gradleHome

        // caches/<version>
        for dir in fs.childDirectories(gradle.appendingPathComponent("caches")) where Self.startsWithDigit(dir.lastPathComponent) {
            let v = dir.lastPathComponent
            items.append(used.contains(v)
                ? .kept(section, path: dir, title: "Gradle \(v) cache", detail: "kept · in use by a project")
                : .removal(section, path: dir, title: "Gradle \(v) cache", detail: "unused Gradle \(v)", risk: .rebuildCost))
        }

        // wrapper/dists/gradle-<version>-(bin|all)
        for dir in fs.childDirectories(gradle.appendingPathComponent("wrapper/dists")) {
            guard let v = Self.wrapperDistVersion(dir.lastPathComponent) else { continue }
            let title = "Gradle \(v) wrapper (\(dir.lastPathComponent.hasSuffix("-all") ? "all" : "bin"))"
            items.append(used.contains(v)
                ? .kept(section, path: dir, title: title, detail: "kept · in use by a project")
                : .removal(section, path: dir, title: title, detail: "unused Gradle \(v)", risk: .rebuildCost))
        }

        // daemon/<version>: only logs and registry files. Used ones aren't worth listing.
        for dir in fs.childDirectories(gradle.appendingPathComponent("daemon"))
            where Self.startsWithDigit(dir.lastPathComponent) && !used.contains(dir.lastPathComponent) {
            let v = dir.lastPathComponent
            items.append(.removal(section, path: dir, title: "Gradle \(v) daemon logs", detail: "daemon logs, Gradle \(v)", risk: .none))
        }

        return ScanOutput(items: items, notes: ["In use: " + sortedUsed.joined(separator: ", ")])
    }

    // MARK: Parsing

    private static let distributionRegex = try! NSRegularExpression(pattern: #"gradle-([0-9][0-9A-Za-z.-]*)-(bin|all)\.zip"#)

    /// Gradle versions referenced by a `gradle-wrapper.properties` file (normally one, from `distributionUrl`).
    static func versions(inWrapperProperties text: String) -> Set<String> {
        let ns = text as NSString
        let matches = distributionRegex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        return Set(matches.map { ns.substring(with: $0.range(at: 1)) })
    }

    /// `gradle-8.14.3-bin` → `8.14.3`; `gradle-9.0.0-rc-1-all` → `9.0.0-rc-1`.
    static func wrapperDistVersion(_ name: String) -> String? {
        guard name.hasPrefix("gradle-") else { return nil }
        var v = String(name.dropFirst("gradle-".count))
        for suffix in ["-bin", "-all"] where v.hasSuffix(suffix) { v.removeLast(suffix.count) }
        return v.isEmpty ? nil : v
    }

    private static func startsWithDigit(_ s: String) -> Bool { s.first?.isASCII == true && s.first?.isNumber == true }

    // MARK: Finding wrapper files

    /// Every `gradle-wrapper.properties` at most `maxDepth` levels below `root` (like `find -maxdepth 6`),
    /// skipping `node_modules`, `build` and `.git`. Symlinked folders are not followed.
    /// Matched by file name, like the script: any extra match only adds "in use" versions, which is the safe side.
    static func wrapperFiles(under root: URL, _ fs: FileSystem) -> [URL] {
        var result: [URL] = []
        func walk(_ dir: URL, depth: Int) {
            guard !Task.isCancelled, let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return }
            for name in names.sorted() {
                let url = dir.appendingPathComponent(name)
                if fs.isDirectory(url) {
                    if depth < maxDepth, !prunedDirectories.contains(name) { walk(url, depth: depth + 1) }
                } else if name == "gradle-wrapper.properties" {
                    result.append(url)
                }
            }
        }
        walk(root, depth: 1)
        return result
    }
}
