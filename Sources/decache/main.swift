import Foundation
import DecacheCore

// decache — command-line front end for DecacheCore.
// Dry run by default; nothing is removed without --apply.

let usage = """
usage: decache [options]

  --apply             actually remove (default is a dry run)
  --trash             move files, folders and worktrees to the Trash instead of deleting
  --only LIST         comma list: ides,gradle,konan,jetbrains,worktrees,builds,caches,xcode,sdk,devices,docker
  --caches            include npm / uv / pip / CocoaPods / Homebrew caches
  --xcode             include Xcode DerivedData, DeviceSupport, unavailable simulators
  --all-builds        build output in active projects too
  --sandboxes         .intellijPlatform sandboxes in active projects too
  --all-worktrees     every linked worktree (commits kept on branches; uncommitted work flagged)
  --delete-branches   delete a removed worktree's branch when merged
  --devices           remove stale emulators/simulators and unused system images
  --docker            prune Docker build cache + dangling images
  --docker-all        also stopped containers + every unused image (volumes never touched)
  --roots A:B:C       project folders (default ~/Projects:~/StudioProjects:~/AndroidStudioProjects)
  --keep-ides N  --keep-konan N  --project-idle-days N  --worktree-idle-days N
  --derived-data-days N  --device-idle-days N
  --json              print items as JSON lines instead of a table
  -h, --help
"""

let sectionFlags: [String: [SectionID]] = [
    "ides": [.gradleIDEs], "gradle": [.gradleVersions], "konan": [.kotlinNative], "jetbrains": [.jetbrains],
    "worktrees": [.worktrees], "builds": [.projectBuilds], "caches": [.packageCaches], "xcode": [.xcode],
    "sdk": [.androidSDK], "devices": [.androidDevices, .iosSimulators], "docker": [.docker],
]

var settings = Settings()
var apply = false, json = false, wantCaches = false, wantXcode = false
var only: Set<SectionID>?

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("decache: \(message)\n\n\(usage)\n".utf8))
    exit(2)
}

var args = Array(CommandLine.arguments.dropFirst())
func intArg(_ flag: String) -> Int {
    guard !args.isEmpty, let n = Int(args.removeFirst()), n >= 0 else { fail("\(flag) needs a number") }
    return n
}
while !args.isEmpty {
    let a = args.removeFirst()
    switch a {
    case "--apply": apply = true
    case "--trash": settings.deletionMode = .trash
    case "--caches": wantCaches = true
    case "--xcode": wantXcode = true
    case "--all-builds": settings.allBuilds = true
    case "--sandboxes": settings.sandboxes = true
    case "--all-worktrees": settings.allWorktrees = true
    case "--delete-branches": settings.deleteMergedBranches = true
    case "--devices": settings.cleanDevices = true
    case "--docker": settings.dockerMode = .safe
    case "--docker-all": settings.dockerMode = .all
    case "--json": json = true
    case "--roots":
        guard !args.isEmpty else { fail("--roots needs a value") }
        settings.projectRoots = args.removeFirst().split(separator: ":").map(String.init)
    case "--only":
        guard !args.isEmpty else { fail("--only needs a list") }
        var set = Set<SectionID>()
        for name in args.removeFirst().split(separator: ",").map(String.init) {
            guard let s = sectionFlags[name] else { fail("unknown section '\(name)'") }
            set.formUnion(s)
        }
        only = set
    case "--keep-ides": settings.keepIDEs = intArg(a)
    case "--keep-konan": settings.keepKotlinNative = intArg(a)
    case "--project-idle-days": settings.projectIdleDays = intArg(a)
    case "--worktree-idle-days": settings.worktreeIdleDays = intArg(a)
    case "--derived-data-days": settings.derivedDataDays = intArg(a)
    case "--device-idle-days": settings.deviceIdleDays = intArg(a)
    case "-h", "--help": print(usage); exit(0)
    default: fail("unknown option \(a)")
    }
}

// Like the script: caches and Xcode are opt-in unless named with --only.
var sections = only ?? Set(SectionID.allCases)
if only == nil {
    if !wantCaches { sections.remove(.packageCaches) }
    if !wantXcode { sections.remove(.xcode) }
}

// MARK: Output helpers

let tty = isatty(STDOUT_FILENO) == 1 && !json
func c(_ code: String, _ s: String) -> String { tty ? "\u{1B}[\(code)m\(s)\u{1B}[0m" : s }
func pad(_ s: String, _ n: Int) -> String { s.count >= n ? s : s + String(repeating: " ", count: n - s.count) }
func lpad(_ s: String, _ n: Int) -> String { s.count >= n ? s : String(repeating: " ", count: n - s.count) + s }
let trashMode = settings.deletionMode == .trash

func label(_ item: CleanupItem) -> String {
    switch item.disposition {
    case .keep: return c("32", pad("keep", 13))
    case .info: return c("2", pad("info", 13))
    case .blocked: return c("33", pad("blocked", 13))
    case .remove:
        let usesTrash = trashMode && (item.action?.canUseTrash ?? false)
        let verb: String
        if case .command? = item.action { verb = apply ? "ran" : "would run" }
        else { verb = usesTrash ? (apply ? "trashed" : "would trash") : (apply ? "deleted" : "would delete") }
        return c(item.risk == .dataLoss ? "1;31" : "31", pad(verb, 13))
    }
}

func row(_ item: CleanupItem) -> String {
    let size = item.bytes > 0 ? ByteFormat.string(item.bytes) : ""
    var detail = item.detail
    if item.risk == .dataLoss { detail += " · may lose data" }
    if item.disposition == .blocked { detail += " · Gradle daemon running" }
    return "  \(label(item)) \(lpad(size, 8))  \(item.title)  \(c("2", detail))"
}

func jsonLine(_ object: [String: Any]) {
    if let d = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) {
        print(String(decoding: d, as: UTF8.self))
    }
}

// MARK: Run

let context = Engine.makeContext(settings: settings)
let engine = Engine()
let freeBefore = context.fileSystem.freeSpace(at: context.paths.home) ?? 0
if !json {
    let mode = apply ? c("31", "APPLY") : c("33", "dry run") + " (use --apply to remove)"
    print("\(c("1", "decache")) — \(mode)\(trashMode ? " · " + c("32", "to Trash") : "")   free now: \(ByteFormat.string(freeBefore))")
}

var report = await engine.scan(context, sections: sections)
if settings.dockerMode == .reportOnly {
    // The app offers "Unused images" as an unticked row to review. There is no review here and --apply removes
    // every candidate, so without --docker or --docker-all Docker is only reported.
    for si in report.sections.indices where report.sections[si].section == .docker {
        for ii in report.sections[si].items.indices where report.sections[si].items[ii].disposition == .remove {
            report.sections[si].items[ii].disposition = .info
            report.sections[si].items[ii].action = nil
        }
        report.sections[si].notes = report.sections[si].notes.map {
            $0 == DockerScanner.reportOnlyNote ? "Docker is only reported. Add --docker or --docker-all to clean it." : $0
        }
    }
}
if report.gradleDaemonsRunning && !json {
    print(c("33", "  Gradle/Kotlin daemons are running — Gradle cache items are listed but blocked. Close the IDE first."))
}

for section in report.sections {
    if json {
        for note in section.notes { jsonLine(["type": "note", "section": section.section.rawValue, "text": note]) }
        for item in section.items {
            var o: [String: Any] = ["type": "item", "id": item.id, "section": item.section.rawValue, "title": item.title,
                                    "detail": item.detail, "bytes": item.bytes, "disposition": item.disposition.rawValue,
                                    "risk": item.risk.rawValue]
            if let p = item.path { o["path"] = p.path }
            if let d = item.lastUsed { o["lastUsed"] = ISO8601DateFormatter().string(from: d) }
            jsonLine(o)
        }
        continue
    }
    print("\n\(c("1", "== \(section.section.title) =="))")
    for note in section.notes { print("  " + c("33", note)) }
    if section.items.isEmpty && section.notes.isEmpty { print("  nothing found") }
    for item in section.items { print(row(item)) }
}

let candidates = report.allItems.filter { $0.disposition == .remove }
if json {
    jsonLine(["type": "summary", "candidateBytes": report.candidateBytes, "blockedBytes": report.blockedBytes,
              "freeBytes": freeBefore, "applied": apply])
}

guard apply else {
    if !json {
        let verb = trashMode ? "move ~\(ByteFormat.string(report.candidateBytes)) to the Trash" : "free ~\(ByteFormat.string(report.candidateBytes))"
        print("\n\(c("1", "Would \(verb).")) Re-run with --apply to do it.")
        if report.blockedBytes > 0 {
            print(c("33", "+ \(ByteFormat.string(report.blockedBytes)) more is blocked while Gradle daemons run."))
        }
    }
    exit(0)
}

// --apply: the CLI removes every candidate, including data-loss ones the app would leave unticked,
// matching the script. Results are reported per item.
if !json { print("\n\(c("1", "Removing \(candidates.count) item(s)…"))") }
let quiet = json
let summary = await Executor(engine: engine).execute(candidates, context: context) { event in
    guard !quiet, case .finished(let result) = event else { return }
    switch result.outcome {
    case .skipped(let why): print("  " + c("33", "skipped") + "  \(result.item.title) — \(why)")
    case .failed(let why): print("  " + c("31", "failed ") + "  \(result.item.title) — \(why)")
    default: break
    }
    for note in result.notes { print("           " + c("2", "\(result.item.title): \(note)")) }
}
let freeAfter = context.fileSystem.freeSpace(at: context.paths.home) ?? freeBefore
if json {
    jsonLine(["type": "result", "freedBytes": summary.freedBytes, "trashedBytes": summary.trashedBytes,
              "failures": summary.failures.count, "freeBytes": freeAfter])
} else {
    var line = "\(c("1", "Done.")) Freed ~\(ByteFormat.string(summary.freedBytes))"
    if summary.trashedBytes > 0 { line += ", moved ~\(ByteFormat.string(summary.trashedBytes)) to the Trash (empty it to free the space)" }
    print("\n" + line + ". Free now: \(ByteFormat.string(freeAfter)).")
    if !summary.failures.isEmpty { print(c("31", "\(summary.failures.count) item(s) failed — see above.")) }
}
exit(summary.failures.isEmpty ? 0 : 1)
