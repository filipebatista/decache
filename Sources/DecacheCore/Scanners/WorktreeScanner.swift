import Foundation

/// Linked git worktrees that are safe to remove (script: `clean_worktrees` / `evaluate_worktree`).
///
/// Default rules: a worktree is a candidate only when it is unlocked, has no uncommitted or
/// untracked files, its HEAD is merged into the default branch or pushed, and it has been idle
/// for `worktreeIdleDays`. With `allWorktrees` every linked worktree is a candidate; the ones
/// with uncommitted files are marked `.dataLoss` so they are not ticked by default.
public struct WorktreeScanner: CleanupScanner {
    public let section = SectionID.worktrees

    public init() {}

    public func scan(_ context: ScanContext) async -> ScanOutput {
        let git = context.git
        var items: [CleanupItem] = []

        for repo in ProjectDiscovery.repositories(in: ProjectDiscovery.roots(context), fileSystem: context.fileSystem) {
            if Task.isCancelled { break }
            // Registrations whose folder is already gone. `prune -n` is a dry run.
            if await git.hasStaleWorktreeEntries(repo) {
                items.append(CleanupItem(
                    id: "worktrees:prune:\(repo.path)", section: .worktrees, title: "stale worktree entries",
                    detail: "\(repo.lastPathComponent): git still lists worktrees whose folder is gone",
                    disposition: .remove, risk: .none,
                    action: .command(executable: "git", arguments: ["-C", repo.path, "worktree", "prune"]),
                    path: nil))
            }

            let linked = await git.worktrees(of: repo).filter { !$0.isMain && !$0.isBare }
            guard !linked.isEmpty else { continue }
            let base = await git.defaultBranch(of: repo)
            for entry in linked {
                if Task.isCancelled { break }
                let wt = ProjectDiscovery.canonical(entry.path)
                guard context.fileSystem.isDirectory(wt) else { continue }
                items.append(await evaluate(entry, at: wt, repository: repo, base: base, context))
            }
        }
        return ScanOutput(items: items)
    }

    private func evaluate(_ entry: WorktreeEntry, at wt: URL, repository repo: URL, base: String?,
                          _ context: ScanContext) async -> CleanupItem {
        let git = context.git
        // Must come first: it reads the index modification date, which a later git command could refresh.
        let last = await git.lastActivity(of: wt)
        let idle = context.daysSince(last)
        let status = await git.uncommittedCount(in: wt)           // --no-optional-locks: never writes the index
        let dirty = status ?? 0
        var merged = false
        if let base { merged = await git.isHeadMerged(in: wt, into: base) }
        let unpushed = await git.unpushedCount(in: wt, base: base)

        let branch = entry.isDetached ? nil : entry.branch
        let title = "\(repo.lastPathComponent) · \(wt.lastPathComponent)" + (branch.map { " [\($0)]" } ?? "")
        let baseName = base ?? "the default branch"
        let idleText = ProjectDiscovery.idleText(idle, last: last)

        // Removing a folder takes everything in it along. Another checkout inside (usually in an ignored folder, so
        // `git status` calls this one clean) has its own work: it must be handled first, in every mode.
        if let inner = ProjectDiscovery.nestedCheckout(in: wt, fileSystem: context.fileSystem) {
            return .kept(.worktrees, path: wt, title: title, detail: "contains another checkout (\(inner.lastPathComponent))", lastUsed: last)
        }

        let detail: String
        let risk: Risk
        if !context.settings.allWorktrees {
            if status == nil {
                return .kept(.worktrees, path: wt, title: title, detail: "git can't read its status", lastUsed: last)
            }
            if let reason = keepReason(locked: entry.isLocked, dirty: dirty, merged: merged, unpushed: unpushed,
                                       idle: idle, base: baseName, idleDays: context.settings.worktreeIdleDays) {
                return .kept(.worktrees, path: wt, title: title, detail: reason, lastUsed: last)
            }
            detail = (merged ? "merged into \(baseName)" : "pushed") + " · " + idleText
            risk = .none
        } else {
            var parts = [idleText]
            if entry.isLocked { parts.append("locked") }
            if branch == nil {
                // The executor saves HEAD as this branch before removing a detached worktree.
                parts.append("detached — HEAD will be saved as branch backup/\(wt.lastPathComponent)")
            } else if let branch, !merged, unpushed > 0 {
                parts.append("\(ProjectDiscovery.plural(unpushed, "unpushed commit")) \(unpushed == 1 ? "stays" : "stay") on branch \(branch)")
            }
            if dirty > 0 { parts.append("\(ProjectDiscovery.plural(dirty, "uncommitted file"))") }
            if status == nil { parts.append("git can't tell if it has uncommitted files") }
            detail = parts.joined(separator: " · ")
            risk = dirty > 0 || status == nil ? .dataLoss : .none
        }

        let removal = WorktreeRemoval(
            repository: repo, worktree: wt, branch: branch, locked: entry.isLocked,
            needsForce: dirty > 0 || status == nil || entry.isLocked,
            // `git branch -d` only deletes merged branches anyway; we only ask for it when merged.
            deleteBranchAfter: context.settings.deleteMergedBranches && merged && branch != nil)
        return CleanupItem(section: .worktrees, title: title, detail: detail, disposition: .remove, risk: risk,
                           action: .removeWorktree(removal), path: wt, lastUsed: last,
                           consequence: "Removes this worktree's folder, including files git ignores in it, such as .env or local.properties. Its commits stay in the repository.")
    }

    /// Why a worktree is kept under the default rules, checked in the script's order; nil = candidate.
    private func keepReason(locked: Bool, dirty: Int, merged: Bool, unpushed: Int, idle: Int,
                            base: String, idleDays: Int) -> String? {
        if locked { return "locked" }
        if dirty > 0 { return "\(ProjectDiscovery.plural(dirty, "uncommitted/untracked file"))" }
        if !merged && unpushed > 0 {
            return "\(ProjectDiscovery.plural(unpushed, "commit")) not merged into \(base) and not pushed"
        }
        if idle < idleDays { return "active \(ProjectDiscovery.plural(idle, "day")) ago" }
        return nil
    }

    public func revalidate(_ item: CleanupItem, in context: ScanContext) async -> Revalidation {
        guard case .removeWorktree(let w)? = item.action else { return .ok }
        guard context.fileSystem.exists(w.worktree) else { return .gone }
        if ProjectDiscovery.nestedCheckout(in: w.worktree, fileSystem: context.fileSystem) != nil {
            return .changed("it now contains another checkout")
        }
        // With --all-worktrees the user accepted dirty/locked worktrees; the removal already uses force.
        guard !context.settings.allWorktrees else { return .ok }

        let wtPath = ProjectDiscovery.canonical(w.worktree).path
        let entry = await context.git.worktrees(of: w.repository)
            .first { ProjectDiscovery.canonical($0.path).path == wtPath }
        if entry?.isLocked == true && !w.locked { return .changed("the worktree is now locked") }
        guard let dirty = await context.git.uncommittedCount(in: w.worktree) else {
            return .changed("git can't read its status")
        }
        if dirty > 0 && !w.needsForce {
            return .changed("\(ProjectDiscovery.plural(dirty, "uncommitted/untracked file")) since the scan")
        }
        return .ok
    }
}
