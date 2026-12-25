import Foundation

/// One entry of `git worktree list --porcelain`.
public struct WorktreeEntry: Hashable, Sendable {
    public var path: URL
    public var head: String?
    /// Short branch name ("feature/x"); nil when detached or bare.
    public var branch: String?
    public var isDetached: Bool
    public var isBare: Bool
    public var isLocked: Bool
    /// git thinks the folder is gone (`prunable`).
    public var isPrunable: Bool
    /// The first entry is the main checkout.
    public var isMain: Bool
}

/// The git operations Decache needs. Every call goes through `ProcessRunning`.
public struct GitClient: Sendable {
    public var runner: any ProcessRunning
    public var fileSystem: FileSystem

    public init(runner: any ProcessRunning, fileSystem: FileSystem) {
        self.runner = runner
        self.fileSystem = fileSystem
    }

    private func git(_ dir: URL, _ args: [String]) async -> ProcessResult? {
        try? await runner.run("git", ["-C", dir.path] + args, in: nil)
    }

    // MARK: Queries

    public func worktrees(of repository: URL) async -> [WorktreeEntry] {
        guard let r = await git(repository, ["worktree", "list", "--porcelain"]), r.succeeded else { return [] }
        return Self.parseWorktreeList(r.stdout)
    }

    /// Parse `git worktree list --porcelain` output.
    public static func parseWorktreeList(_ text: String) -> [WorktreeEntry] {
        var entries: [WorktreeEntry] = []
        var current: WorktreeEntry?
        func flush() {
            if var e = current {
                e.isMain = entries.isEmpty
                entries.append(e)
            }
            current = nil
        }
        for raw in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(raw)
            if line.isEmpty { flush(); continue }
            if line.hasPrefix("worktree ") {
                flush()
                current = WorktreeEntry(path: URL(fileURLWithPath: String(line.dropFirst(9))), head: nil, branch: nil,
                                        isDetached: false, isBare: false, isLocked: false, isPrunable: false, isMain: false)
            } else if line.hasPrefix("HEAD ") {
                current?.head = String(line.dropFirst(5))
            } else if line.hasPrefix("branch ") {
                var b = String(line.dropFirst(7))
                if b.hasPrefix("refs/heads/") { b = String(b.dropFirst(11)) }
                current?.branch = b
            } else if line == "detached" {
                current?.isDetached = true
            } else if line == "bare" {
                current?.isBare = true
            } else if line == "locked" || line.hasPrefix("locked ") {
                current?.isLocked = true
            } else if line == "prunable" || line.hasPrefix("prunable ") {
                current?.isPrunable = true
            }
        }
        flush()
        return entries
    }

    /// origin's default branch ("origin/main"), else the first of main/master/develop/trunk that exists locally.
    public func defaultBranch(of repository: URL) async -> String? {
        if let r = await git(repository, ["symbolic-ref", "-q", "--short", "refs/remotes/origin/HEAD"]), r.succeeded {
            let b = r.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            if !b.isEmpty { return b }
        }
        for b in ["main", "master", "develop", "trunk"] {
            if let r = await git(repository, ["show-ref", "-q", "--verify", "refs/heads/\(b)"]), r.succeeded { return b }
        }
        return nil
    }

    /// Newest of: HEAD commit time and the checkout's index modification time.
    /// Call this *before* any command that may refresh the index (e.g. a plain `git status`).
    public func lastActivity(of checkout: URL) async -> Date? {
        var newest: Date?
        if let r = await git(checkout, ["log", "-1", "--format=%ct"]), r.succeeded,
           let t = TimeInterval(r.stdout.trimmingCharacters(in: .whitespacesAndNewlines)) {
            newest = Date(timeIntervalSince1970: t)
        }
        if let gd = await absoluteGitDir(of: checkout),
           let idx = fileSystem.modificationDate(gd.appendingPathComponent("index")),
           idx > (newest ?? .distantPast) {
            newest = idx
        }
        return newest
    }

    public func absoluteGitDir(of checkout: URL) async -> URL? {
        guard let r = await git(checkout, ["rev-parse", "--absolute-git-dir"]), r.succeeded else { return nil }
        let p = r.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return p.isEmpty ? nil : URL(fileURLWithPath: p)
    }

    /// Number of modified + untracked entries, or `nil` when git can't tell (never assume "clean" then).
    /// Uses `--no-optional-locks` so it never touches the index, and asks for untracked files explicitly
    /// because `status.showUntrackedFiles=no` would hide them.
    public func uncommittedCount(in checkout: URL) async -> Int? {
        guard let r = try? await runner.run("git", ["--no-optional-locks", "-C", checkout.path, "status", "--porcelain",
                                                    "--untracked-files=normal"], in: nil),
              r.succeeded else { return nil }
        return r.lines.count
    }

    /// True if HEAD of `checkout` is contained in `base`.
    public func isHeadMerged(in checkout: URL, into base: String) async -> Bool {
        await git(checkout, ["merge-base", "--is-ancestor", "HEAD", base])?.succeeded ?? false
    }

    /// Commits on HEAD that are neither in `base` nor on any remote branch.
    public func unpushedCount(in checkout: URL, base: String?) async -> Int {
        var args = ["rev-list", "--count", "HEAD", "--not"]
        if let base { args.append(base) }
        args.append("--remotes")
        guard let r = await git(checkout, args), r.succeeded,
              let n = Int(r.stdout.trimmingCharacters(in: .whitespacesAndNewlines)) else { return 1 }
        return n
    }

    public func headCommit(of checkout: URL) async -> String? {
        guard let r = await git(checkout, ["rev-parse", "HEAD"]), r.succeeded else { return nil }
        return r.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// True if `git worktree prune` would remove stale entries.
    public func hasStaleWorktreeEntries(_ repository: URL) async -> Bool {
        guard let r = await git(repository, ["worktree", "prune", "-n", "-v"]) else { return false }
        return !(r.stdout + r.stderr).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    // MARK: Mutations (throw on failure)

    public func pruneWorktrees(_ repository: URL) async throws {
        try await runner.check("git", ["-C", repository.path, "worktree", "prune"])
    }

    /// `git worktree remove`; `force` adds `--force --force` (needed for locked or dirty worktrees).
    public func removeWorktree(_ worktree: URL, repository: URL, force: Bool) async throws {
        var args = ["-C", repository.path, "worktree", "remove"]
        if force { args += ["--force", "--force"] }
        args.append(worktree.path)
        try await runner.check("git", args)
    }

    public func unlockWorktree(_ worktree: URL, repository: URL) async {
        _ = await git(repository, ["worktree", "unlock", worktree.path])
    }

    /// Create a branch pointing at `commit` and return its name. An existing branch is never moved: if `name`
    /// already points elsewhere, "name-2", "name-3"… is used, so an earlier backup stays reachable.
    @discardableResult
    public func createBranch(_ name: String, at commit: String, repository: URL) async throws -> String {
        var candidate = name
        var n = 2
        while let r = await git(repository, ["rev-parse", "-q", "--verify", "refs/heads/\(candidate)"]), r.succeeded {
            if r.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == commit { return candidate }
            candidate = "\(name)-\(n)"
            n += 1
        }
        try await runner.check("git", ["-C", repository.path, "branch", candidate, commit])
        return candidate
    }

    /// Safe delete (`git branch -d`): git refuses unless the branch is merged.
    public func deleteMergedBranch(_ name: String, repository: URL) async throws {
        try await runner.check("git", ["-C", repository.path, "branch", "-d", name])
    }
}
