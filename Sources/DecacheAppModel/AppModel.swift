import Foundation
import Observation
import DecacheCore

/// The app's state: scanning, reviewing, confirming, executing and the results.
///
///     idle ──scan──▶ scanning ──▶ reviewing ──requestClean──▶ confirming ──confirm──▶ executing ──▶ done
///       ▲               │cancel        ▲  │quick clean (menu bar, after its own alert) ──▶ executing
///       └───────────────┘              └──────────── dismissResults ◀──────────────────────────────┘
///
/// Scans never delete anything; only `confirmClean()` / `startQuickClean()` (each preceded by a
/// confirmation in the UI) run the executor.
@Observable
@MainActor
public final class AppModel {
    public enum Phase: String, Equatable, Sendable {
        case idle, scanning, reviewing, confirming, executing, done
    }

    /// Result of a background (weekly) scan, used for the low-space notification.
    public struct BackgroundScanResult: Equatable, Sendable {
        public var candidateBytes: Int64
        public var freeSpace: Int64?
        public var isLowOnSpace: Bool
        /// Body for a low-space notification; `nil` when space is fine.
        public var notificationBody: String?
    }

    // MARK: State

    public private(set) var phase: Phase = .idle
    /// Sections in display order; filled progressively while scanning.
    public private(set) var sections: [SectionResult] = []
    public private(set) var report: ScanReport?
    public private(set) var selection = Selection()
    /// Sections expected from the running scan (for "5 of 11 sections").
    public private(set) var expectedSectionCount = 0
    public private(set) var progress: ExecutionProgress?
    public private(set) var summary: ExecutionSummary?
    /// The run in progress / just finished was a menu-bar Quick Clean.
    public private(set) var lastRunWasQuickClean = false
    public private(set) var freeSpace: Int64?
    public private(set) var state: AppState
    /// Non-fatal problems to show the user (unreadable settings, log not writable…).
    public private(set) var warnings: [String] = []
    /// Gradle daemons were stopped from the app since the last scan.
    public private(set) var daemonsStoppedSinceScan = false

    private var storedSettings: Settings
    private var storedPreferences: AppPreferences

    /// Scan/cleanup settings. Saved to disk on every change.
    public var settings: Settings {
        get { storedSettings }
        set {
            guard newValue != storedSettings else { return }
            storedSettings = newValue
            persist(newValue, to: settingsStore, what: "settings")
        }
    }

    /// App-only preferences (menu bar, Dock). Saved to disk on every change.
    public var preferences: AppPreferences {
        get { storedPreferences }
        set {
            guard newValue != storedPreferences else { return }
            storedPreferences = newValue
            persist(newValue, to: preferencesStore, what: "preferences")
        }
    }

    // MARK: Dependencies

    private let environment: AppEnvironment
    private let settingsStore: JSONFileStore<Settings>
    private let preferencesStore: JSONFileStore<AppPreferences>
    private let stateStore: JSONFileStore<AppState>
    private let history: HistoryLog
    @ObservationIgnored private var scanTask: Task<Void, Never>?
    @ObservationIgnored private var executeTask: Task<Void, Never>?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var arrivedSections: Set<SectionID> = []
    /// When the results on screen were scanned. `state.lastScanDate` is no substitute: a weekly scan that runs
    /// while results are open refreshes that date, but not the results.
    @ObservationIgnored private var resultsDate: Date?
    /// The results on screen are too old to clean from; the UI asks for a new scan. Kept up to date by
    /// `refreshFreeSpace()`, which the app calls every minute, and checked again when a cleanup is asked for.
    public private(set) var resultsExpired = false
    @ObservationIgnored private var freeSpaceBeforeRun: Int64?
    @ObservationIgnored private var runSettings = Settings()

    public init(environment: AppEnvironment = .live()) {
        self.environment = environment
        settingsStore = JSONFileStore(url: environment.settingsURL)
        preferencesStore = JSONFileStore(url: environment.preferencesURL)
        stateStore = JSONFileStore(url: environment.stateURL)
        history = HistoryLog(url: environment.historyURL)

        var warnings: [String] = []
        switch settingsStore.loadResult() {
        case .loaded(let s):
            storedSettings = s
        case .missing:
            storedSettings = Settings()
        case .corrupt:
            storedSettings = Settings()
            let backup = settingsStore.preserveCorruptFile()
            warnings.append("The settings file couldn't be read, so the defaults are used"
                            + (backup.map { " (the old file was kept as \($0.lastPathComponent))." } ?? "."))
        }
        var preferences = preferencesStore.load() ?? AppPreferences()
        // The defaults delete right away. If the user's choice was lost with the settings file, ask again
        // rather than turn "move to the Trash" into a permanent delete.
        if !warnings.isEmpty { preferences.hasChosenDeletionMode = false }
        storedPreferences = preferences
        state = stateStore.load() ?? AppState()
        self.warnings = warnings
    }

    public var historyLogURL: URL { history.url }
    public var trashURL: URL { AppPaths.trash(home: environment.home) }
    public var home: URL { environment.home }

    // MARK: Derived values

    public var allItems: [CleanupItem] { sections.flatMap(\.items) }
    public var selectedItems: [CleanupItem] { selection.selectedItems(in: allItems) }
    public var selectedBytes: Int64 { selection.bytes(in: allItems) }
    public var selectedCount: Int { selectedItems.count }
    public var selectedDataLossItems: [CleanupItem] { selectedItems.filter { $0.risk == .dataLoss } }
    public var candidateBytes: Int64 { sections.reduce(0) { $0 + $1.candidateBytes } }
    public var blockedBytes: Int64 { sections.reduce(0) { $0 + $1.blockedBytes } }
    /// For size bars: the largest section's candidate size.
    public var largestSectionBytes: Int64 { sections.map(\.candidateBytes).max() ?? 0 }

    /// "Safe to clear now": candidates rated safe. Never larger than `candidateBytes` ("found").
    public func safeNowBytes(now: Date = Date()) -> Int64 {
        ItemPresentation.safeNowBytes(in: allItems, now: now)
    }
    public func safeNowBytes(in id: SectionID, now: Date = Date()) -> Int64 {
        ItemPresentation.safeNowBytes(in: section(id)?.items ?? [], now: now)
    }

    public func section(_ id: SectionID) -> SectionResult? { sections.first { $0.section == id } }
    public func candidateBytes(in id: SectionID) -> Int64 { section(id)?.candidateBytes ?? 0 }
    public func selectedBytes(in id: SectionID) -> Int64 { selection.bytes(in: section(id)?.items ?? []) }
    public func selectionState(in id: SectionID) -> Selection.State { selection.state(of: section(id)?.items ?? []) }

    /// Some Gradle sections are blocked because a daemon is running.
    public var gradleDaemonsBlocking: Bool {
        guard !daemonsStoppedSinceScan else { return false }
        if report?.gradleDaemonsRunning == true { return true }
        return allItems.contains { $0.disposition == .blocked }
    }

    public var needsFullDiskAccess: Bool {
        PermissionHint.suggestsFullDiskAccess(sections: sections, summary: summary)
    }

    public var isLowOnSpace: Bool { FreeSpaceText.isLow(freeSpace, thresholdGB: storedSettings.lowSpaceWarningGB) }

    public var canClean: Bool { phase == .reviewing && !selectedItems.isEmpty && !needsWelcome && !resultsExpired }

    // MARK: First-run welcome

    /// True until the user has chosen how removed items are handled (Trash or delete right away).
    /// Nothing can be cleaned before that, from the window or from the menu bar.
    public var needsWelcome: Bool { !storedPreferences.hasChosenDeletionMode }

    /// The welcome's one decision. Saved with the settings; changeable later under Settings → General.
    public func chooseDeletionMode(_ mode: DeletionMode) {
        var s = storedSettings
        s.deletionMode = mode
        s.deletionOverrides = [:]   // the welcome choice applies everywhere; sections can be overridden again later
        settings = s
        var p = storedPreferences
        p.hasChosenDeletionMode = true
        preferences = p
    }

    /// The summary shown in the confirmation sheet; always computed from the current settings,
    /// which are also the ones the run uses.
    public var confirmation: ConfirmationSummary? {
        phase == .confirming ? ConfirmationSummary(items: selectedItems, settings: storedSettings) : nil
    }

    // MARK: Selection

    public func isSelectable(_ item: CleanupItem) -> Bool { Selection.isSelectable(item) }
    public func isSelected(_ item: CleanupItem) -> Bool { selection.contains(item) }

    public func setSelected(_ item: CleanupItem, _ selected: Bool) {
        guard phase == .scanning || phase == .reviewing else { return }
        selection.set(item, selected: selected)
    }

    public func toggle(_ item: CleanupItem) { setSelected(item, !isSelected(item)) }

    public func setAllSelected(_ selected: Bool, in id: SectionID) {
        guard phase == .scanning || phase == .reviewing, let items = section(id)?.items else { return }
        selection.setAll(items, selected: selected)
    }

    public func resetSelectionToDefaults() {
        guard phase == .reviewing else { return }
        selection = Selection.defaults(for: allItems, now: environment.now())
    }

    // MARK: Scanning

    public var isBusy: Bool { phase == .scanning || phase == .executing }

    /// Start a scan in the background (UI entry point).
    public func startScan() {
        guard let gen = beginScan() else { return }
        scanTask = Task { await self.runScan(generation: gen) }
    }

    /// Scan and wait for the result.
    public func scan() async {
        guard let gen = beginScan() else { return }
        let task = Task { await self.runScan(generation: gen) }
        scanTask = task   // so that Cancel Scan stops a background scan too
        await task.value
    }

    public func cancelScan() {
        guard phase == .scanning else { return }
        generation += 1
        scanTask?.cancel()
        scanTask = nil
        sections = []
        report = nil
        selection = Selection()
        phase = .idle
    }

    private func beginScan() -> Int? {
        guard !isBusy else { return nil }
        generation += 1
        sections = []
        report = nil
        selection = Selection()
        summary = nil
        progress = nil
        arrivedSections = []
        daemonsStoppedSinceScan = false
        expectedSectionCount = environment.services.sectionCount(storedSettings.enabledSections)
        phase = .scanning
        return generation
    }

    private func runScan(generation gen: Int) async {
        let report = await environment.services.scan(storedSettings, nil) { result in
            Task { @MainActor in self.receive(result, generation: gen) }
        }
        guard gen == generation, phase == .scanning else { return }
        finishScan(report)
    }

    private func receive(_ result: SectionResult, generation gen: Int) {
        guard gen == generation, phase == .scanning else { return }
        arrivedSections.insert(result.section)
        sections.removeAll { $0.section == result.section }
        sections.append(result)
        sections.sort { Self.order($0.section) < Self.order($1.section) }
        selection.addDefaults(for: result.items, now: environment.now())
    }

    private func finishScan(_ report: ScanReport) {
        self.report = report
        resultsDate = environment.now()
        resultsExpired = false
        sections = report.sections
        for s in report.sections where !arrivedSections.contains(s.section) {
            selection.addDefaults(for: s.items, now: environment.now())
        }
        selection.restrict(to: report.allItems)
        freeSpace = environment.services.freeSpace() ?? report.freeSpaceBefore
        recordScan(candidateBytes: report.candidateBytes, daemonsRunning: report.gradleDaemonsRunning)
        phase = .reviewing
    }

    private func recordScan(candidateBytes: Int64, daemonsRunning: Bool) {
        state.lastScanDate = environment.now()
        state.lastScanCandidateBytes = candidateBytes
        state.lastScanFreeSpace = freeSpace
        state.lastScanDaemonsRunning = daemonsRunning
        persist(state, to: stateStore, what: "app state")
    }

    static func order(_ id: SectionID) -> Int { SectionID.allCases.firstIndex(of: id) ?? 0 }

    // MARK: Cleaning

    public func requestClean() {
        refreshResultsAge()
        guard canClean else { return }
        phase = .confirming
    }

    /// Inline "Delete permanently" on a row: run this one item now. The row already showed what is lost and
    /// asked for the second confirmation, so the confirmation sheet is skipped; progress and results still show.
    /// Only for items that skip the Trash (commands, or sections set to delete right away).
    public func deleteNow(_ item: CleanupItem) {
        guard let gen = beginInlineDelete(item) else { return }
        executeTask = Task { await self.runExecution(generation: gen) }
    }

    /// `deleteNow` and wait for it (tests).
    public func deleteNowAndWait(_ item: CleanupItem) async {
        guard let gen = beginInlineDelete(item) else { return }
        await runExecution(generation: gen)
    }

    private func beginInlineDelete(_ item: CleanupItem) -> Int? {
        refreshResultsAge()
        guard phase == .reviewing, !needsWelcome, !resultsExpired, Selection.isSelectable(item),
              allItems.contains(where: { $0.id == item.id }),
              ItemPresentation.isPermanent(item, settings: storedSettings) else { return nil }
        return beginRun([item], quick: false)
    }

    public func cancelClean() {
        guard phase == .confirming else { return }
        phase = .reviewing
    }

    /// Run the confirmed selection in the background (UI entry point).
    public func confirmClean() {
        guard phase == .confirming, let gen = beginRun(selectedItems, quick: false) else { return }
        executeTask = Task { await self.runExecution(generation: gen) }
    }

    /// Confirm and wait for the run to finish.
    public func clean() async {
        guard phase == .confirming, let gen = beginRun(selectedItems, quick: false) else { return }
        await runExecution(generation: gen)
    }

    public func cancelExecution() {
        guard phase == .executing else { return }
        progress?.isCancelling = true
        executeTask?.cancel()
    }

    @ObservationIgnored private var runItems: [CleanupItem] = []

    private func beginRun(_ items: [CleanupItem], quick: Bool) -> Int? {
        guard !items.isEmpty else { return nil }
        generation += 1
        runItems = items
        runSettings = storedSettings
        lastRunWasQuickClean = quick
        freeSpaceBeforeRun = environment.services.freeSpace() ?? freeSpace
        progress = ExecutionProgress(total: items.count, totalBytes: items.reduce(0) { $0 + $1.bytes })
        summary = nil
        phase = .executing
        return generation
    }

    private func runExecution(generation gen: Int) async {
        let summary = await environment.services.execute(runItems, runSettings) { event in
            Task { @MainActor in self.apply(event, generation: gen) }
        }
        guard gen == generation else { return }
        finishRun(summary)
    }

    private func apply(_ event: ExecutionEvent, generation gen: Int) {
        guard gen == generation, phase == .executing else { return }
        progress?.apply(event)
    }

    private func finishRun(_ summary: ExecutionSummary) {
        executeTask = nil
        self.summary = summary
        progress?.currentItem = nil
        progress?.completed = summary.results.count
        progress?.bytesDone = summary.freedBytes + summary.trashedBytes

        let after = environment.services.freeSpace()
        freeSpace = after ?? freeSpace
        let now = environment.now()
        state.lastCleanDate = now
        state.lastCleanFreedBytes = summary.freedBytes
        state.lastCleanTrashedBytes = summary.trashedBytes
        let done = Set(summary.results.filter { $0.outcome.isSuccess }.map(\.id))
        state.lastScanCandidateBytes = sections.flatMap(\.candidates).filter { !done.contains($0.id) }.reduce(0) { $0 + $1.bytes }
        persist(state, to: stateStore, what: "app state")

        let entry = HistoryLog.entry(for: summary, settings: runSettings, date: now,
                                     freeSpaceBefore: freeSpaceBeforeRun, freeSpaceAfter: after)
        do {
            try history.append(entry)
        } catch {
            warnings.append("Couldn't write the history log: \(error.localizedDescription)")
        }
        phase = .done
    }

    /// Leave the results: items handled successfully disappear from the list; failures stay.
    public func dismissResults() {
        guard phase == .done else { return }
        if let summary {
            let handled = Set(summary.results.filter { result in
                if result.outcome.isSuccess { return true }
                if case .skipped("already gone") = result.outcome { return true }
                return false
            }.map(\.id))
            sections = sections.map { section in
                var s = section
                s.items.removeAll { handled.contains($0.id) }
                return s
            }
        }
        selection.restrict(to: allItems)
        summary = nil
        progress = nil
        lastRunWasQuickClean = false
        phase = sections.isEmpty ? .idle : .reviewing
    }

    public func dismissWarning(_ warning: String) {
        warnings.removeAll { $0 == warning }
    }

    // MARK: Quick Clean (menu bar)

    /// Results older than this can't be cleaned, from the window or with Quick Clean.
    public static let maxScanAge: TimeInterval = 24 * 3600

    private func refreshResultsAge() {
        let expired = report != nil && !hasRecentScan(now: environment.now())
        if resultsExpired != expired { resultsExpired = expired }
    }

    public func hasRecentScan(now: Date) -> Bool {
        guard report != nil, let last = resultsDate else { return false }
        return now.timeIntervalSince(last) < Self.maxScanAge
    }

    /// No-risk candidates of the current results (caches, build output). Empty unless reviewing.
    public var quickCleanItems: [CleanupItem] {
        guard phase == .reviewing else { return [] }
        return QuickClean.items(from: allItems, now: environment.now())
    }

    public var quickCleanBytes: Int64 { quickCleanItems.reduce(0) { $0 + $1.bytes } }

    /// What the Quick Clean alert says; `nil` when Quick Clean isn't available.
    public func quickCleanSummary(now: Date) -> ConfirmationSummary? {
        guard !needsWelcome, hasRecentScan(now: now), !quickCleanItems.isEmpty else { return nil }
        return ConfirmationSummary(items: quickCleanItems, settings: storedSettings, scope: .quickClean)
    }

    /// Run Quick Clean in the background. Call only after the user confirmed `quickCleanSummary`.
    public func startQuickClean() {
        guard quickCleanSummary(now: environment.now()) != nil,
              let gen = beginRun(quickCleanItems, quick: true) else { return }
        executeTask = Task { await self.runExecution(generation: gen) }
    }

    /// Quick Clean and wait for it (tests).
    public func quickClean() async {
        guard quickCleanSummary(now: environment.now()) != nil,
              let gen = beginRun(quickCleanItems, quick: true) else { return }
        await runExecution(generation: gen)
    }

    // MARK: Gradle daemons

    public static let stopDaemonsCommand = (tool: "pkill", arguments: ["-f", "GradleDaemon|KotlinCompileDaemon"])

    public var canStopDaemons: Bool {
        guard !isBusy, !daemonsStoppedSinceScan else { return false }
        return gradleDaemonsBlocking || (report == nil && state.lastScanDaemonsRunning == true)
    }

    /// Stop Gradle/Kotlin daemons (`pkill -f "GradleDaemon|KotlinCompileDaemon"`). The UI then offers a rescan.
    /// Returns false when the command couldn't run. pkill's "nothing matched" (status 1) counts as success.
    @discardableResult
    public func stopGradleDaemons() async -> Bool {
        let cmd = Self.stopDaemonsCommand
        do {
            let result = try await environment.services.runner.run(cmd.tool, cmd.arguments)
            guard result.status == 0 || result.status == 1 else {
                warnings.append("Couldn't stop the Gradle daemons: \(result.stderr.isEmpty ? "pkill exited with \(result.status)" : result.stderr)")
                return false
            }
        } catch {
            warnings.append("Couldn't stop the Gradle daemons: \(error)")
            return false
        }
        daemonsStoppedSinceScan = true
        state.lastScanDaemonsRunning = false
        persist(state, to: stateStore, what: "app state")
        return true
    }

    // MARK: Free space, weekly scan, menu bar

    public func refreshFreeSpace() {
        refreshResultsAge()
        if let value = environment.services.freeSpace() { freeSpace = value }
    }

    public func shouldRunWeeklyScan(now: Date) -> Bool {
        guard storedSettings.weeklyScan else { return false }
        guard let last = state.lastScanDate else { return true }
        return now.timeIntervalSince(last) >= 7 * 86_400
    }

    /// Scan without deleting anything, for the weekly schedule. When the window is idle the results
    /// are loaded for review; otherwise the scan runs silently and only the saved summary is updated.
    public func runBackgroundScan() async -> BackgroundScanResult? {
        switch phase {
        case .scanning, .executing:
            return nil
        case .idle:
            await scan()
            guard phase == .reviewing else { return nil }
        case .reviewing, .confirming, .done:
            let report = await environment.services.scan(storedSettings, nil) { _ in }
            freeSpace = environment.services.freeSpace() ?? report.freeSpaceBefore
            recordScan(candidateBytes: report.candidateBytes, daemonsRunning: report.gradleDaemonsRunning)
        }
        let candidates = state.lastScanCandidateBytes ?? 0
        let low = isLowOnSpace
        var body: String?
        if low, let free = freeSpace {
            body = "Only \(ByteFormat.string(free)) free on your disk."
            if candidates > 0 { body = (body ?? "") + " Decache found \(ByteFormat.string(candidates)) you can clean up." }
        }
        return BackgroundScanResult(candidateBytes: candidates, freeSpace: freeSpace, isLowOnSpace: low, notificationBody: body)
    }

    public func menuBarStatus(now: Date) -> MenuBarStatus {
        let low = isLowOnSpace
        var header = freeSpace.map { "\(ByteFormat.string($0)) free" } ?? "Free space unknown"
        if low { header += " · low space" }

        let lastScan: String
        if let date = report != nil ? resultsDate : state.lastScanDate {
            let bytes = report != nil ? candidateBytes : (state.lastScanCandidateBytes ?? 0)
            lastScan = "\(ByteFormat.string(bytes)) can be freed · scanned \(RelativeTime.string(from: date, to: now))"
        } else {
            lastScan = "Not scanned yet"
        }

        var scanning: String?
        if phase == .scanning {
            scanning = "Scanning… (\(min(sections.count, expectedSectionCount)) of \(expectedSectionCount) sections)"
        }

        let quickBytes = quickCleanBytes
        return MenuBarStatus(
            icon: low ? .lowSpace : .normal,
            label: storedPreferences.showFreeSpaceInMenuBar ? freeSpace.map(FreeSpaceText.short) : nil,
            header: header,
            lastScan: lastScan,
            scanning: scanning,
            canReview: !sections.isEmpty && phase != .scanning,
            quickCleanBytes: quickBytes,
            canQuickClean: quickCleanSummary(now: now) != nil,
            canStopDaemons: canStopDaemons,
            canOpenTrash: (state.lastCleanTrashedBytes ?? 0) > 0)
    }

    // MARK: Settings helpers

    /// Add project folders, stored as "~/…" when inside the home folder. Duplicates are ignored.
    public func addProjectRoots(_ urls: [URL]) {
        var roots = storedSettings.projectRoots
        for url in urls {
            let path = AppPaths.tildePath(url, home: environment.home)
            if !roots.contains(path) { roots.append(path) }
        }
        settings.projectRoots = roots
    }

    public func removeProjectRoot(_ root: String) {
        settings.projectRoots.removeAll { $0 == root }
    }

    public func setSection(_ id: SectionID, enabled: Bool) {
        if enabled { settings.enabledSections.insert(id) } else { settings.enabledSections.remove(id) }
    }

    // MARK: Persistence

    private func persist<Value>(_ value: Value, to store: JSONFileStore<Value>, what: String) {
        do {
            try store.save(value)
        } catch {
            let message = "Couldn't save the \(what): \(error.localizedDescription)"
            if !warnings.contains(message) { warnings.append(message) }
        }
    }
}
