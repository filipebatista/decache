import Foundation
import DecacheCore

/// A throw-away home folder for tests. Removed when the object is deallocated.
public final class TempHome: @unchecked Sendable {
    public let url: URL
    public let now: Date

    public init(now: Date = Date()) {
        // Whole seconds: file systems may drop sub-second precision, which would make "10 days old" read as 9.
        self.now = Date(timeIntervalSince1970: floor(now.timeIntervalSince1970))
        url = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("decache-tests-\(UUID().uuidString)", isDirectory: true)
        try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: url) }

    public var paths: Paths { Paths(home: url) }

    /// URL for a path relative to the home ("Projects/app/build").
    public func at(_ relative: String) -> URL { url.appendingPathComponent(relative) }

    /// Create a folder (and parents). Optionally put a file of `kb` kilobytes in it and age it.
    @discardableResult
    public func dir(_ relative: String, kb: Int = 0, daysOld: Int? = nil) -> URL {
        let u = at(relative)
        try! FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        if kb > 0 { file("\(relative)/blob", kb: kb) }
        if let daysOld { age(relative, days: daysOld, recursive: true) }
        return u
    }

    /// Create a file with `kb` kilobytes of zeros (or `contents`).
    @discardableResult
    public func file(_ relative: String, kb: Int = 0, contents: String? = nil, daysOld: Int? = nil) -> URL {
        let u = at(relative)
        try! FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = contents.map { Data($0.utf8) } ?? Data(count: kb * 1024)
        _ = FileManager.default.createFile(atPath: u.path, contents: data)
        if let daysOld { age(relative, days: daysOld) }
        return u
    }

    /// Set the modification date to `days` days before `now` (optionally for everything inside too).
    public func age(_ relative: String, days: Int, recursive: Bool = false) {
        let date = now.addingTimeInterval(-Double(days) * 86_400)
        let u = at(relative)
        if recursive, let e = FileManager.default.enumerator(atPath: u.path) {
            for case let p as String in e {
                try? FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: u.appendingPathComponent(p).path)
            }
        }
        try? FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: u.path)
    }

    public func exists(_ relative: String) -> Bool { FileManager.default.fileExists(atPath: at(relative).path) }

    /// A context pointing at this home. Uses the real git (and other tools) unless a runner is given.
    public func context(_ settings: Settings = Settings(), runner: (any ProcessRunning)? = nil,
                        daemonsRunning: Bool = false) -> ScanContext {
        var s = settings
        // Default roots relative to this home.
        if s.projectRoots == Settings().projectRoots { s.projectRoots = ["~/Projects", "~/StudioProjects", "~/AndroidStudioProjects"] }
        return ScanContext(settings: s, paths: paths, now: now,
                           runner: runner ?? SystemProcessRunner(environment: GitFixture.environment, home: url),
                           gradleDaemonsRunning: daemonsRunning)
    }
}

/// Runs real git commands to build repositories for tests.
public enum GitFixture {
    public static var environment: [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["GIT_AUTHOR_NAME"] = "Test"; env["GIT_AUTHOR_EMAIL"] = "test@example.com"
        env["GIT_COMMITTER_NAME"] = "Test"; env["GIT_COMMITTER_EMAIL"] = "test@example.com"
        env["GIT_CONFIG_NOSYSTEM"] = "1"
        env["HOME"] = NSTemporaryDirectory()
        return env
    }

    /// Run git in `dir`; crash the test with stderr on failure. `date` sets author+committer dates.
    @discardableResult
    public static func git(_ dir: URL, _ args: String..., date: Date? = nil) -> String {
        git(dir, args, date: date)
    }

    @discardableResult
    public static func git(_ dir: URL, _ args: [String], date: Date? = nil) -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        p.arguments = ["git", "-C", dir.path] + args
        var env = environment
        if let date {
            let s = "@\(Int(date.timeIntervalSince1970)) +0000"
            env["GIT_AUTHOR_DATE"] = s; env["GIT_COMMITTER_DATE"] = s
        }
        p.environment = env
        let out = Pipe(), err = Pipe()
        p.standardOutput = out; p.standardError = err
        try! p.run(); p.waitUntilExit()
        let o = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        if p.terminationStatus != 0 {
            let e = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            fatalError("git \(args.joined(separator: " ")) failed: \(e)")
        }
        return o.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// `git init -b main` with one commit (optionally back-dated), returns the repo URL.
    @discardableResult
    public static func makeRepo(_ url: URL, files: [String: String] = ["README.md": "hi"], commitDate: Date? = nil) -> URL {
        try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        git(url, "init", "-q", "-b", "main")
        for (name, contents) in files {
            let f = url.appendingPathComponent(name)
            try! FileManager.default.createDirectory(at: f.deletingLastPathComponent(), withIntermediateDirectories: true)
            try! contents.write(to: f, atomically: true, encoding: .utf8)
        }
        git(url, "add", "-A")
        git(url, ["commit", "-q", "-m", "init"], date: commitDate)
        return url
    }

    /// Commit a new file in `dir` (optionally back-dated).
    public static func commitFile(_ dir: URL, _ name: String, contents: String = "x", date: Date? = nil) {
        try! contents.write(to: dir.appendingPathComponent(name), atomically: true, encoding: .utf8)
        git(dir, "add", name)
        git(dir, ["commit", "-q", "-m", "add \(name)"], date: date)
    }

    /// Back-date a checkout's index file (what Decache reads as "last activity").
    public static func ageIndex(_ checkout: URL, to date: Date) {
        let gd = git(checkout, "rev-parse", "--absolute-git-dir")
        try? FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: gd + "/index")
    }
}

/// A scripted `ProcessRunning`. Rules match on the tool name and an argument prefix;
/// unmatched tools can be passed through to the real system (e.g. git) or reported missing.
public final class FakeProcessRunner: ProcessRunning, @unchecked Sendable {
    public struct Rule {
        var tool: String
        var argsPrefix: [String]
        var result: ProcessResult
    }

    private let lock = NSLock()
    private var rules: [Rule] = []
    private var _calls: [[String]] = []
    /// Tools this runner pretends are installed (in addition to those with rules).
    public var installed: Set<String>
    /// Tools forwarded to the real system runner (e.g. ["git"]).
    public var passThrough: Set<String>
    private let real = SystemProcessRunner(environment: GitFixture.environment)

    public init(installed: Set<String> = [], passThrough: Set<String> = []) {
        self.installed = installed
        self.passThrough = passThrough
    }

    /// Respond to `tool args…` (prefix match) with the given output. Later rules win.
    public func on(_ tool: String, _ argsPrefix: [String] = [], status: Int32 = 0, stdout: String = "", stderr: String = "") {
        lock.lock(); defer { lock.unlock() }
        rules.append(Rule(tool: tool, argsPrefix: argsPrefix, result: ProcessResult(status: status, stdout: stdout, stderr: stderr)))
        installed.insert(tool)
    }

    /// Every call made, as `[tool] + arguments` (pass-through calls included).
    public var calls: [[String]] { lock.lock(); defer { lock.unlock() }; return _calls }

    /// Calls to one tool, as argument arrays.
    public func calls(to tool: String) -> [[String]] { calls.filter { $0.first == tool }.map { Array($0.dropFirst()) } }

    private func record(_ tool: String, _ arguments: [String]) -> (Rule?, Bool) {
        lock.lock(); defer { lock.unlock() }
        _calls.append([tool] + arguments)
        return (rules.last { $0.tool == tool && arguments.starts(with: $0.argsPrefix) }, installed.contains(tool))
    }

    public func locate(_ tool: String) -> String? {
        if passThrough.contains(tool) { return real.locate(tool) }
        lock.lock(); defer { lock.unlock() }
        return installed.contains(tool) ? "/fake/bin/\(tool)" : nil
    }

    public func run(_ tool: String, _ arguments: [String], in directory: URL?) async throws -> ProcessResult {
        let (match, isInstalled) = record(tool, arguments)
        if passThrough.contains(tool) { return try await real.run(tool, arguments, in: directory) }
        if let match { return match.result }
        if isInstalled { return ProcessResult(status: 0) }
        throw ProcessError.notFound(tool)
    }
}
