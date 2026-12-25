import Foundation

/// Build output in idle projects (script: `clean_builds` / `clean_project_dir` / `clean_project_dir_sandbox_only`).
///
/// Every checkout (main repository, linked worktree, top-level non-git folder) is judged on its own
/// activity. Idle ones (≥ `projectIdleDays`, or any with `allBuilds`) get their Gradle/Xcode/Cargo/Maven
/// output listed; active ones only their IntelliJ plugin sandboxes, and only with `sandboxes`.
public struct ProjectBuildScanner: CleanupScanner {
    public let section = SectionID.projectBuilds

    public init() {}

    public func scan(_ context: ScanContext) async -> ScanOutput {
        let settings = context.settings
        let roots = ProjectDiscovery.roots(context)
        let checkouts = await ProjectDiscovery.checkouts(context)
        let checkoutPaths = Set(checkouts.map(\.url.path))
        var items: [CleanupItem] = []

        for checkout in checkouts {
            if Task.isCancelled { break }
            let last = await ProjectDiscovery.lastActivity(of: checkout.url, context)
            let idle = context.daysSince(last)
            let active = idle < settings.projectIdleDays

            let includeBuilds: Bool
            let includeSandboxes: Bool
            let detail: String
            if active && !settings.allBuilds {
                // Active project: only plugin sandboxes, and only when asked for.
                guard settings.sandboxes else { continue }
                (includeBuilds, includeSandboxes, detail) = (false, true, "active project")
            } else {
                // An idle project's sandbox goes too; an active one's (with allBuilds) only with `sandboxes`.
                (includeBuilds, includeSandboxes) = (true, settings.sandboxes || !active)
                detail = active ? "active project" : ProjectDiscovery.idleText(idle, last: last)
            }

            let others = checkoutPaths.subtracting([checkout.url.path])
            for found in Self.outputFolders(in: checkout.url, otherCheckouts: others,
                                            includeBuilds: includeBuilds, includeSandboxes: includeSandboxes,
                                            fileSystem: context.fileSystem) {
                let isSandbox = found.lastPathComponent == ".intellijPlatform"
                items.append(.removal(
                    .projectBuilds, path: found,
                    title: ProjectDiscovery.displayPath(found, roots: roots, home: context.paths.home),
                    detail: isSandbox ? "plugin sandbox · \(detail)" : detail,
                    // A sandbox holds the test IDE's settings and installed plugins.
                    risk: isSandbox ? .rebuildCost : .none,
                    lastUsed: last))
            }
        }
        return ScanOutput(items: items)
    }

    /// The project may have been worked on since the scan.
    public func revalidate(_ item: CleanupItem, in context: ScanContext) async -> Revalidation {
        guard let path = item.path else { return .ok }
        guard context.fileSystem.exists(path) else { return .gone }
        let settings = context.settings
        let allowedWhenActive = path.lastPathComponent == ".intellijPlatform" ? settings.sandboxes : settings.allBuilds
        guard !allowedWhenActive, let checkout = ProjectDiscovery.checkout(containing: path, context) else { return .ok }
        let idle = context.daysSince(await ProjectDiscovery.lastActivity(of: checkout, context))
        return idle < settings.projectIdleDays ? .changed("the project is active again") : .ok
    }

    // MARK: Folder rules

    /// Names never descended into. `Pods` is CocoaPods' checkout of third-party code.
    static let prunedNames: Set<String> = [".git", "node_modules", ".worktrees", "Pods"]

    /// Folder names that may be build output. Like the script's `find … -prune`, a folder with one
    /// of these names is never descended into, whether or not its rule matches (a source package
    /// called `build` holds sources, not build output).
    static let outputNames: Set<String> = ["build", ".gradle", "target", ".kotlin", ".cxx", ".externalNativeBuild",
                                           ".intellijPlatform"]

    /// Whether a folder called `name` is build output, judging by the files next to it (`siblings`).
    static func isOutput(_ name: String, siblings: Set<String>, includeBuilds: Bool, includeSandboxes: Bool) -> Bool {
        switch name {
        case ".intellijPlatform":
            return includeSandboxes
        case _ where !includeBuilds:
            return false
        case "build":
            // Only next to a Gradle build or an Xcode project, so a package named `build` is safe.
            return !siblings.isDisjoint(with: ["build.gradle", "build.gradle.kts", "settings.gradle", "settings.gradle.kts"])
                || siblings.contains { $0.hasSuffix(".xcodeproj") }
        case ".gradle":
            // Project-level Gradle cache: next to the settings file or the wrapper.
            return !siblings.isDisjoint(with: ["settings.gradle", "settings.gradle.kts", "gradlew"])
        case "target":
            // Cargo or Maven output.
            return !siblings.isDisjoint(with: ["Cargo.toml", "pom.xml"])
        case ".kotlin", ".cxx", ".externalNativeBuild":
            return true
        default:
            return false
        }
    }

    /// Build output folders inside `checkout`, sorted by path. Does not descend into pruned names,
    /// into output-named folders, into linked worktrees, nor into another checkout nested inside
    /// this one (that checkout reports its own output, judged by its own activity).
    static func outputFolders(in checkout: URL, otherCheckouts: Set<String>, includeBuilds: Bool,
                              includeSandboxes: Bool, fileSystem fs: FileSystem) -> [URL] {
        var found: [URL] = []
        var pending = [checkout]
        while !Task.isCancelled, let dir = pending.popLast() {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
            let siblings = Set(names)
            for name in names {
                let child = dir.appendingPathComponent(name)
                guard fs.isDirectory(child),                      // also skips symlinks
                      !prunedNames.contains(name),
                      !ProjectDiscovery.isLinkedWorktree(child, fileSystem: fs),
                      !otherCheckouts.contains(child.path) else { continue }
                if outputNames.contains(name) {
                    // Never offer a folder that has another checkout inside: it would go too.
                    if otherCheckouts.contains(where: { $0.hasPrefix(child.path + "/") }) { continue }
                    if isOutput(name, siblings: siblings, includeBuilds: includeBuilds, includeSandboxes: includeSandboxes) {
                        found.append(child)
                    }
                    continue
                }
                pending.append(child)
            }
        }
        return found.sorted { $0.path < $1.path }
    }
}
