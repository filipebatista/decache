import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// A folder whose build output is evaluated as one unit (script: `ALL_CHECKOUTS`).
struct Checkout: Hashable, Sendable {
    enum Kind: Hashable, Sendable {
        /// A main git checkout (has a `.git` directory).
        case repository
        /// A linked worktree of a repository (`git worktree list`).
        case linkedWorktree
        /// A top-level folder in a project root that is not a git checkout.
        case plainFolder
    }

    var url: URL
    var kind: Kind
}

/// Finding projects under the configured roots. Shared by the worktree and build-output scanners.
/// Mirrors the script's `list_repos` and the checkout list built in `clean_builds`.
enum ProjectDiscovery {
    /// `.git` folders are looked for up to this depth below a root (script: `find -maxdepth 4`),
    /// so a repository itself can be at most 3 levels deep.
    static let repositorySearchDepth = 4

    /// Folders never descended into while looking for repositories.
    static let skippedWhileSearching: Set<String> = ["node_modules", "build", ".worktrees"]

    /// The real path (symlinks resolved), so our paths compare equal to the ones git prints
    /// (on macOS the temp folder and some homes live behind `/var` → `/private/var`).
    /// Foundation's `resolvingSymlinksInPath` is not used: on macOS it strips `/private` again.
    static func canonical(_ url: URL) -> URL {
        guard let p = realpath(url.path, nil) else { return url.standardizedFileURL }
        defer { free(p) }
        return URL(fileURLWithPath: String(cString: p))
    }

    /// A linked git worktree: its `.git` is a *file* pointing into `<repo>/.git/worktrees/…`.
    /// Tools often keep these in sub-folders of a project (e.g. `.worktrees/…`); they are reached
    /// through `git worktree list` and judged on their own, so searches never descend into them.
    /// (A submodule's `.git` file points into `.git/modules/…` and is not matched.)
    static func isLinkedWorktree(_ url: URL, fileSystem fs: FileSystem) -> Bool {
        let dotGit = url.appendingPathComponent(".git")
        guard fs.exists(dotGit), !fs.isDirectory(dotGit), let text = fs.readText(dotGit) else { return false }
        // "…/worktrees/<name>" and nothing after it: a submodule of a linked worktree points deeper,
        // into ".git/worktrees/<name>/modules/<submodule>".
        guard text.hasPrefix("gitdir:"), let r = text.range(of: "/worktrees/", options: .backwards) else { return false }
        return !text[r.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines).contains("/")
    }

    /// The project roots that exist, canonicalised.
    static func roots(_ context: ScanContext) -> [URL] {
        var seen = Set<String>()
        return context.projectRoots.map(canonical).filter { seen.insert($0.path).inserted }
    }

    // MARK: Repositories

    /// Main git checkouts: folders containing a `.git` *directory* (a linked worktree's or a
    /// submodule's `.git` is a file and is not matched). Repositories nested inside other
    /// repositories are found too. Deduplicated and sorted by path.
    static func repositories(in roots: [URL], fileSystem fs: FileSystem) -> [URL] {
        var found = Set<String>()

        // `depth` is the folder's depth below the root; its `.git` would be at `depth + 1`.
        func search(_ dir: URL, depth: Int) {
            if Task.isCancelled { return }
            let children = fs.childDirectories(dir)    // symlinks are not followed
            if children.contains(where: { $0.lastPathComponent == ".git" }) {
                found.insert(dir.path)
            }
            // A child at `depth + 1` has its `.git` at `depth + 2`, which must stay within the limit.
            guard depth + 2 <= repositorySearchDepth else { return }
            for child in children {
                let name = child.lastPathComponent
                if name == ".git" || skippedWhileSearching.contains(name) || isLinkedWorktree(child, fileSystem: fs) { continue }
                search(child, depth: depth + 1)
            }
        }

        for root in roots.map(canonical) where fs.isDirectory(root) {
            search(root, depth: 0)
        }
        return found.sorted().map { URL(fileURLWithPath: $0) }
    }

    /// A git checkout (clone or linked worktree) inside `folder`, if there is one within
    /// `repositorySearchDepth` levels. Submodules don't count: they belong to the checkout around them.
    static func nestedCheckout(in folder: URL, fileSystem fs: FileSystem) -> URL? {
        func search(_ dir: URL, depth: Int) -> URL? {
            for child in fs.childDirectories(dir) {
                let name = child.lastPathComponent
                if name == ".git" || name == "node_modules" || name == "build" { continue }
                if fs.isDirectory(child.appendingPathComponent(".git")) || isLinkedWorktree(child, fileSystem: fs) { return child }
                if depth < repositorySearchDepth, let found = search(child, depth: depth + 1) { return found }
            }
            return nil
        }
        return search(folder, depth: 1)
    }

    // MARK: Build files

    /// Folders that hold a project's own build logic (convention plugins, `Versions.kt`).
    static func isBuildLogic(_ name: String) -> Bool {
        let n = name.lowercased().filter { $0 != "-" && $0 != "_" }
        return n == "buildsrc" || n.hasPrefix("buildlogic") || n.hasPrefix("conventionplugin")
    }

    /// Files that say which SDK, NDK or Kotlin version a project needs: Gradle scripts, version catalogs and
    /// `gradle.properties` at most `maxDepth` levels below `root`, plus the sources of its build logic, whose
    /// package folders go deeper. Build output and tooling folders are skipped; symlinks are not followed.
    static func buildFiles(under root: URL, maxDepth: Int = 6, _ fs: FileSystem) -> [URL] {
        let pruned: Set<String> = ["node_modules", ".git", ".gradle", ".idea", "Pods"]
        var result: [URL] = []
        func walk(_ dir: URL, depth: Int, limit: Int, buildLogic: Bool, inSources: Bool) {
            guard !Task.isCancelled, let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return }
            for name in names.sorted() {
                let url = dir.appendingPathComponent(name)
                if fs.isDirectory(url) {
                    // `build` is output, except as a package name inside build-logic sources (com/acme/build).
                    guard depth < limit, !pruned.contains(name), name != "build" || inSources else { continue }
                    let entersLogic = !buildLogic && isBuildLogic(name)
                    walk(url, depth: depth + 1, limit: entersLogic ? depth + 12 : limit,
                         buildLogic: buildLogic || entersLogic, inSources: inSources || (buildLogic && name == "src"))
                } else if name == "gradle.properties" || name.hasSuffix(".gradle") || name.hasSuffix(".gradle.kts")
                            || name.hasSuffix(".versions.toml")
                            || (buildLogic && [".kt", ".java", ".groovy"].contains(where: name.hasSuffix)) {
                    result.append(url)
                }
            }
        }
        walk(root, depth: 1, limit: maxDepth, buildLogic: false, inSources: false)
        return result
    }

    // MARK: Checkouts

    /// Every main repository, its linked worktrees (only those whose folder exists), and the
    /// top-level non-git folders directly inside each root. Sorted by path.
    static func checkouts(_ context: ScanContext) async -> [Checkout] {
        let fs = context.fileSystem
        let roots = roots(context)
        var byPath: [String: Checkout] = [:]

        for repo in repositories(in: roots, fileSystem: fs) {
            if Task.isCancelled { break }
            byPath[repo.path] = Checkout(url: repo, kind: .repository)
            for entry in await context.git.worktrees(of: repo) where !entry.isMain && !entry.isBare {
                let wt = canonical(entry.path)
                guard fs.isDirectory(wt), byPath[wt.path] == nil else { continue }
                byPath[wt.path] = Checkout(url: wt, kind: .linkedWorktree)
            }
        }

        // Like the script's `"$root"/*/`: hidden folders are skipped.
        for root in roots {
            for child in fs.childDirectories(root) where !child.lastPathComponent.hasPrefix(".") {
                guard !fs.exists(child.appendingPathComponent(".git")), byPath[child.path] == nil else { continue }
                byPath[child.path] = Checkout(url: child, kind: .plainFolder)
            }
        }
        return byPath.keys.sorted().compactMap { byPath[$0] }
    }

    /// Last activity of a checkout: git activity when it is a git checkout (`.git` exists, file or folder),
    /// otherwise the folder's own modification date.
    static func lastActivity(of checkout: URL, _ context: ScanContext) async -> Date? {
        if context.fileSystem.exists(checkout.appendingPathComponent(".git")) {
            return await context.git.lastActivity(of: checkout)
        }
        return context.fileSystem.modificationDate(checkout)
    }

    /// The checkout `path` belongs to: the closest repository or linked worktree above it, or else the
    /// top-level folder in a project root. Submodules belong to the checkout around them.
    static func checkout(containing path: URL, _ context: ScanContext) -> URL? {
        let fs = context.fileSystem
        let roots = Set(roots(context).map(\.path))
        var dir = canonical(path).deletingLastPathComponent()
        while dir.path != "/" {
            if fs.isDirectory(dir.appendingPathComponent(".git")) || isLinkedWorktree(dir, fileSystem: fs) { return dir }
            let parent = dir.deletingLastPathComponent()
            if roots.contains(parent.path) { return dir }
            dir = parent
        }
        return nil
    }

    // MARK: Display

    /// Path relative to the deepest root containing it ("app/shared/build"); otherwise `~/…` or absolute.
    static func displayPath(_ url: URL, roots: [URL], home: URL) -> String {
        let p = url.path
        if let root = roots.filter({ p.hasPrefix($0.path + "/") }).max(by: { $0.path.count < $1.path.count }) {
            return String(p.dropFirst(root.path.count + 1))
        }
        for h in Set([home.path, canonical(home).path]) where p.hasPrefix(h + "/") {
            return "~/" + p.dropFirst(h.count + 1)
        }
        return p
    }

    /// "idle 12 days" (or a fallback when the activity date is unknown).
    static func idleText(_ days: Int, last: Date?) -> String {
        guard last != nil else { return "no recorded activity" }
        return "idle \(plural(days, "day"))"
    }

    static func plural(_ n: Int, _ word: String) -> String {
        "\(n) \(word)\(n == 1 ? "" : "s")"
    }
}
