import Foundation

/// Result of one section.
public struct SectionResult: Identifiable, Sendable {
    public var id: SectionID { section }
    public var section: SectionID
    public var items: [CleanupItem]
    public var notes: [String]
    public var duration: TimeInterval
    /// Why this section could not be scanned (see `ScanOutput.unavailable`); `nil` when it was.
    public var unavailable: String? = nil

    public var candidates: [CleanupItem] { items.filter { $0.disposition == .remove } }
    public var candidateBytes: Int64 { candidates.reduce(0) { $0 + $1.bytes } }
    public var blockedBytes: Int64 { items.filter { $0.disposition == .blocked }.reduce(0) { $0 + $1.bytes } }
}

public struct ScanReport: Sendable {
    public var sections: [SectionResult]
    public var freeSpaceBefore: Int64?
    public var gradleDaemonsRunning: Bool
    public var finishedAt: Date

    public var allItems: [CleanupItem] { sections.flatMap(\.items) }
    public var candidateBytes: Int64 { sections.reduce(0) { $0 + $1.candidateBytes } }
    public var blockedBytes: Int64 { sections.reduce(0) { $0 + $1.blockedBytes } }
}

/// Runs scanners and assembles a report.
public struct Engine: Sendable {
    public var scanners: [any CleanupScanner]

    public init(scanners: [any CleanupScanner] = ScannerRegistry.all) {
        self.scanners = scanners
    }

    public func scanner(for section: SectionID) -> (any CleanupScanner)? {
        scanners.first { $0.section == section }
    }

    /// Build a context for the real machine.
    /// `home` defaults to `$HOME` (falling back to the account's home folder).
    public static func makeContext(settings: Settings,
                                   home: URL? = nil,
                                   environment: [String: String] = ProcessInfo.processInfo.environment,
                                   runner: (any ProcessRunning)? = nil) -> ScanContext {
        let home = home ?? environment["HOME"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.homeDirectoryForCurrentUser
        return ScanContext(settings: settings, paths: Paths(home: home, environment: environment),
                           runner: runner ?? SystemProcessRunner(environment: environment, home: home))
    }

    /// Project folders that exist but macOS (or permissions) won't let us read.
    public static func unreadableProjectRoots(_ context: ScanContext) -> [URL] {
        context.settings.projectRootURLs(home: context.paths.home).filter { context.fileSystem.isUnreadableDirectory($0) }
    }

    /// If a section depends on the project folders and some can't be read, say so instead of letting a quiet
    /// "nothing found" pass for a clean result. When none of the folders can be read and nothing was found,
    /// the whole section is "not available"; otherwise a note says which folders were skipped.
    static func checkAccess(_ output: ScanOutput, section: SectionID, context: ScanContext) -> ScanOutput {
        guard section.readsProjectFolders else { return output }
        let denied = unreadableProjectRoots(context)
        guard !denied.isEmpty else { return output }
        var out = output
        if section.judgesByProjectUse {
            for i in out.items.indices { out.items[i].usageUnverified = true }
        }
        let names = denied.map(\.lastPathComponent).joined(separator: ", ")
        let allDenied = context.projectRoots.count == denied.count
        if allDenied && output.items.isEmpty && output.unavailable == nil {
            out.unavailable = "No access to \(names)"
            out.notes = ["Decache can't read \(names). Give it Full Disk Access to scan your projects."]
        } else {
            out.notes.append("Skipped \(names): Decache can't read it. Full Disk Access lets it look inside.")
        }
        return out
    }

    /// True if a Gradle or Kotlin compile daemon is running.
    public static func gradleDaemonsRunning(_ runner: any ProcessRunning) async -> Bool {
        guard let r = try? await runner.run("pgrep", ["-f", "GradleDaemon|KotlinCompileDaemon"]) else { return false }
        return r.succeeded && !r.lines.isEmpty
    }

    /// Scan the enabled sections concurrently. `onSection` is called as each section finishes
    /// (on an arbitrary task) so a UI can show results progressively. Cancelling the task stops the disk work
    /// within moments (a tool that is already running finishes first); the report is then incomplete, so drop it.
    public func scan(_ baseContext: ScanContext,
                     sections: Set<SectionID>? = nil,
                     onSection: (@Sendable (SectionResult) -> Void)? = nil) async -> ScanReport {
        var context = baseContext
        context.gradleDaemonsRunning = await Self.gradleDaemonsRunning(context.runner)
        let wanted = sections ?? context.settings.enabledSections
        let active = scanners.filter { wanted.contains($0.section) }
        let ctx = context

        var results: [SectionID: SectionResult] = [:]
        await withTaskGroup(of: SectionResult.self) { group in
            for scanner in active {
                group.addTask {
                    let start = Date()
                    var output = await scanner.scan(ctx)
                    output = Self.checkAccess(output, section: scanner.section, context: ctx)
                    output.items = await Self.measure(output.items, ctx)
                    if ctx.gradleDaemonsRunning && scanner.section.needsGradleIdle {
                        output.items = output.items.map { item in
                            var i = item
                            if i.disposition == .remove { i.disposition = .blocked }
                            return i
                        }
                    }
                    return SectionResult(section: scanner.section, items: output.items, notes: output.notes,
                                         duration: Date().timeIntervalSince(start),
                                         unavailable: output.unavailable)
                }
            }
            for await result in group {
                if Task.isCancelled { continue }
                results[result.section] = result
                onSection?(result)
            }
        }

        // Stable order, then drop candidates contained in another candidate (e.g. build/ inside a worktree being removed).
        var ordered = SectionID.allCases.compactMap { results[$0] }
        ordered = Self.removeNestedCandidates(ordered)
        return ScanReport(sections: ordered,
                          freeSpaceBefore: ctx.fileSystem.freeSpace(at: ctx.paths.home),
                          gradleDaemonsRunning: ctx.gradleDaemonsRunning,
                          finishedAt: Date())
    }

    /// Fill in `bytes` for items that have a path but no size yet.
    static func measure(_ items: [CleanupItem], _ ctx: ScanContext) async -> [CleanupItem] {
        let toMeasure = items.filter { $0.bytes == 0 && $0.path != nil }.compactMap(\.path)
        guard !toMeasure.isEmpty else { return items }
        let sizes = await ctx.sizes.allocatedSizes(of: Array(Set(toMeasure)))
        return items.map { item in
            guard item.bytes == 0, let p = item.path, let s = sizes[p] else { return item }
            var i = item
            i.bytes = s
            return i
        }
    }

    /// An item inside a candidate folder is removed together with it: drop it from its own section
    /// (otherwise it would be counted twice, or shown as "kept" although it goes away with its parent)
    /// and name it in the parent's detail so nothing disappears silently.
    static func removeNestedCandidates(_ sections: [SectionResult]) -> [SectionResult] {
        let parents = sections.flatMap(\.items)
            .filter { $0.disposition == .remove || $0.disposition == .blocked }
            .compactMap { item in item.path.map { (id: item.id, path: $0.standardizedFileURL.path) } }
        guard !parents.isEmpty else { return sections }

        var absorbed: [String: [String]] = [:]   // parent id -> titles of items inside it
        func parent(of item: CleanupItem) -> String? {
            guard let p = item.path?.standardizedFileURL.path else { return nil }
            // the closest (longest) containing candidate
            return parents.filter { $0.path != p && p.hasPrefix($0.path + "/") }
                .max { $0.path.count < $1.path.count }?.id
        }
        var result = sections.map { s -> SectionResult in
            var s = s
            s.items.removeAll { item in
                guard let pid = parent(of: item) else { return false }
                absorbed[pid, default: []].append(item.title)
                return true
            }
            return s
        }
        guard !absorbed.isEmpty else { return result }
        for si in result.indices {
            for ii in result[si].items.indices {
                guard let names = absorbed[result[si].items[ii].id] else { continue }
                let shown = names.prefix(3).joined(separator: ", ")
                let more = names.count > 3 ? " and \(names.count - 3) more" : ""
                result[si].items[ii].detail += " · includes \(shown)\(more)"
            }
        }
        return result
    }
}
