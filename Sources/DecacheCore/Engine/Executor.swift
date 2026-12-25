import Foundation

public enum ItemOutcome: Sendable, Equatable {
    case deleted
    case trashed(URL?)
    case ran
    /// Not done, and that's fine (already gone, changed since the scan, blocked…).
    case skipped(String)
    case failed(String)

    public var isSuccess: Bool {
        switch self {
        case .deleted, .trashed, .ran: return true
        case .skipped, .failed: return false
        }
    }
}

public struct ItemResult: Sendable, Identifiable {
    public var id: String { item.id }
    public var item: CleanupItem
    public var outcome: ItemOutcome
    /// Extra information, e.g. "branch backup/wip created", "branch feature deleted".
    public var notes: [String]
}

public enum ExecutionEvent: Sendable {
    case started(CleanupItem, index: Int, total: Int)
    case finished(ItemResult)
}

public struct ExecutionSummary: Sendable {
    public var results: [ItemResult]
    /// Bytes deleted permanently or freed by commands.
    public var freedBytes: Int64
    /// Bytes moved to the Trash (freed once the Trash is emptied).
    public var trashedBytes: Int64
    public var failures: [ItemResult] { results.filter { if case .failed = $0.outcome { return true }; return false } }
    public var wasCancelled: Bool
}

/// Performs the selected items: delete, move to Trash, remove worktrees, run commands.
/// Each item is re-validated by its scanner first. Items run one at a time, in order; cancelling
/// the surrounding task stops before the next item.
public struct Executor: Sendable {
    public var engine: Engine

    public init(engine: Engine = Engine()) { self.engine = engine }

    public func execute(_ items: [CleanupItem], context: ScanContext,
                        onEvent: (@Sendable (ExecutionEvent) -> Void)? = nil) async -> ExecutionSummary {
        var results: [ItemResult] = []
        var freed: Int64 = 0, trashed: Int64 = 0
        var cancelled = false
        var rescans: [SectionID: [CleanupItem]] = [:]
        let runnable = items.filter { $0.disposition == .remove && $0.action != nil }

        for (index, item) in runnable.enumerated() {
            if Task.isCancelled { cancelled = true; break }
            onEvent?(.started(item, index: index, total: runnable.count))
            guard let result = await perform(item, context, rescans: &rescans) else { cancelled = true; break }
            switch result.outcome {
            case .deleted, .ran: freed += item.bytes
            case .trashed: trashed += item.bytes
            default: break
            }
            results.append(result)
            onEvent?(.finished(result))
        }
        return ExecutionSummary(results: results, freedBytes: freed, trashedBytes: trashed, wasCancelled: cancelled)
    }

    /// Why an item found by the last scan should stay after all, judged by a new scan of its section.
    private func reasonToKeep(_ item: CleanupItem, scanner: any CleanupScanner, _ ctx: ScanContext,
                              rescans: inout [SectionID: [CleanupItem]]) async -> String? {
        guard scanner.rescansBeforeRemoval else { return nil }
        // A folder that became unreadable since the scan may hold the project that uses this item.
        if item.usageUnverified != true, !Engine.unreadableProjectRoots(ctx).isEmpty {
            return "a project folder can't be read"
        }
        if rescans[item.section] == nil { rescans[item.section] = await scanner.scan(ctx).items }
        let match = rescans[item.section]?.first { $0.id == item.id }
        return match?.disposition == .remove ? nil : match?.detail ?? "it is no longer offered for removal"
    }

    /// `nil` when the run was cancelled before the item was touched.
    func perform(_ item: CleanupItem, _ ctx: ScanContext,
                 rescans: inout [SectionID: [CleanupItem]]) async -> ItemResult? {
        guard let action = item.action else { return ItemResult(item: item, outcome: .skipped("nothing to do"), notes: []) }
        let scanner = engine.scanner(for: item.section)
        if let scanner {
            switch await scanner.revalidate(item, in: ctx) {
            case .ok: break
            case .gone: return ItemResult(item: item, outcome: .skipped("already gone"), notes: [])
            case .changed(let why): return ItemResult(item: item, outcome: .skipped("changed since the scan: \(why)"), notes: [])
            }
            if let why = await reasonToKeep(item, scanner: scanner, ctx, rescans: &rescans) {
                return ItemResult(item: item, outcome: .skipped("changed since the scan: \(why)"), notes: [])
            }
        }
        if item.section.needsGradleIdle, await Engine.gradleDaemonsRunning(ctx.runner) {
            return ItemResult(item: item, outcome: .skipped("a Gradle daemon is running"), notes: [])
        }

        // The checks above read less of the disk once the task is cancelled, so their "nothing uses it" can't be trusted.
        if Task.isCancelled { return nil }

        let useTrash = action.canUseTrash && ctx.settings.deletionMode(for: item.section) == .trash
        var notes: [String] = []
        let outcome: ItemOutcome
        do {
            switch action {
            case .deletePath(let url):
                if useTrash {
                    outcome = .trashed(try ctx.fileSystem.trash(url))
                } else {
                    try ctx.fileSystem.remove(url)
                    outcome = .deleted
                }
            case .removeWorktree(let w):
                outcome = try await removeWorktree(w, useTrash: useTrash, ctx, notes: &notes)
            case .command(let exe, let args):
                try await ctx.runner.check(exe, args)
                outcome = .ran
            }
        } catch {
            return ItemResult(item: item, outcome: .failed(String(describing: error)), notes: notes)
        }
        if outcome.isSuccess, let scanner { await scanner.didRemove(item, in: ctx) }
        return ItemResult(item: item, outcome: outcome, notes: notes)
    }

    private func removeWorktree(_ w: WorktreeRemoval, useTrash: Bool, _ ctx: ScanContext,
                                notes: inout [String]) async throws -> ItemOutcome {
        let git = ctx.git
        // A detached worktree's commits would become unreachable: keep them on a backup branch.
        if w.branch == nil, let head = await git.headCommit(of: w.worktree) {
            let name = try await git.createBranch(w.backupBranchName, at: head, repository: w.repository)
            notes.append("HEAD saved as branch \(name)")
        }
        let outcome: ItemOutcome
        if useTrash {
            if w.locked { await git.unlockWorktree(w.worktree, repository: w.repository) }
            let name = "\(w.repository.lastPathComponent) worktree \(w.worktree.lastPathComponent)"
            let dest = try ctx.fileSystem.trash(w.worktree, displayName: name)
            try await git.pruneWorktrees(w.repository)
            outcome = .trashed(dest)
        } else {
            try await git.removeWorktree(w.worktree, repository: w.repository, force: w.needsForce || w.locked)
            outcome = .deleted
        }
        if w.deleteBranchAfter, let branch = w.branch {
            if (try? await git.deleteMergedBranch(branch, repository: w.repository)) != nil {
                notes.append("branch \(branch) deleted")
            } else {
                notes.append("branch \(branch) kept (git reports it isn't fully merged)")
            }
        }
        return outcome
    }
}
