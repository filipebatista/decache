import Foundation

public struct ProcessResult: Sendable, Hashable {
    public var status: Int32
    public var stdout: String
    public var stderr: String

    public init(status: Int32, stdout: String = "", stderr: String = "") {
        self.status = status
        self.stdout = stdout
        self.stderr = stderr
    }

    public var succeeded: Bool { status == 0 }

    /// Exit status reported for a tool that was stopped because it took too long (as `timeout(1)` does).
    public static let timedOutStatus: Int32 = 124
    public var timedOut: Bool { status == Self.timedOutStatus }
    /// stdout split into non-empty lines.
    public var lines: [String] { stdout.split(whereSeparator: \.isNewline).map(String.init) }
}

public enum ProcessError: Error, CustomStringConvertible, Sendable {
    case notFound(String)
    case failed(command: String, status: Int32, stderr: String)

    public var description: String {
        switch self {
        case .notFound(let tool): return "\(tool) not found"
        case .failed(let cmd, let status, let err):
            let msg = err.trimmingCharacters(in: .whitespacesAndNewlines)
            return "\(cmd) failed (exit \(status))\(msg.isEmpty ? "" : ": \(msg)")"
        }
    }
}

/// Runs external tools (git, xcrun, docker, brew…). Arguments are passed as an array,
/// never through a shell. Tests use `FakeProcessRunner`.
public protocol ProcessRunning: Sendable {
    /// Absolute path of a tool, or nil when it isn't installed.
    func locate(_ tool: String) -> String?
    /// Run a tool. `tool` is a name ("git") or an absolute path. Throws `ProcessError.notFound`
    /// when the tool is missing; a non-zero exit status is *not* an error (check `status`).
    func run(_ tool: String, _ arguments: [String], in directory: URL?) async throws -> ProcessResult
    /// Like `run`, but stop the tool after `timeout` seconds and report `ProcessResult.timedOutStatus`.
    /// Only for read-only queries: a cleanup command must never be stopped half-way.
    func run(_ tool: String, _ arguments: [String], timeout: TimeInterval) async throws -> ProcessResult
}

extension ProcessRunning {
    public func run(_ tool: String, _ arguments: [String]) async throws -> ProcessResult {
        try await run(tool, arguments, in: nil)
    }

    /// Runners that can't stop a tool (test fakes) ignore the limit.
    public func run(_ tool: String, _ arguments: [String], timeout: TimeInterval) async throws -> ProcessResult {
        try await run(tool, arguments, in: nil)
    }

    /// `output` with a time limit, for read-only queries.
    public func output(_ tool: String, _ arguments: [String], timeout: TimeInterval) async -> String? {
        guard let r = try? await run(tool, arguments, timeout: timeout), r.succeeded else { return nil }
        return r.stdout
    }

    /// Run and return stdout, or nil if the tool is missing or exits non-zero.
    public func output(_ tool: String, _ arguments: [String], in directory: URL? = nil) async -> String? {
        guard let r = try? await run(tool, arguments, in: directory), r.succeeded else { return nil }
        return r.stdout
    }

    /// Run and throw if the tool is missing or exits non-zero.
    @discardableResult
    public func check(_ tool: String, _ arguments: [String], in directory: URL? = nil) async throws -> ProcessResult {
        let r = try await run(tool, arguments, in: directory)
        guard r.succeeded else {
            throw ProcessError.failed(command: ([tool] + arguments).joined(separator: " "), status: r.status, stderr: r.stderr)
        }
        return r
    }
}

/// Real implementation backed by `Foundation.Process`.
public struct SystemProcessRunner: ProcessRunning {
    /// Apps launched from Finder get a minimal PATH, so common tool locations are searched too.
    public var searchPaths: [String]
    public var environment: [String: String]

    public init(environment: [String: String] = ProcessInfo.processInfo.environment, home: URL? = nil) {
        let homePath = home?.path ?? environment["HOME"] ?? NSHomeDirectory()
        var paths = (environment["PATH"] ?? "").split(separator: ":").map(String.init)
        paths += ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin",
                  "/Applications/Docker.app/Contents/Resources/bin",
                  "\(homePath)/Library/Android/sdk/cmdline-tools/latest/bin",
                  "\(homePath)/Library/Android/sdk/emulator"]
        var seen = Set<String>()
        self.searchPaths = paths.filter { !$0.isEmpty && seen.insert($0).inserted }
        var env = environment
        env["PATH"] = searchPaths.joined(separator: ":")
        env["GIT_TERMINAL_PROMPT"] = "0"   // never block on credential prompts
        self.environment = env
    }

    public func locate(_ tool: String) -> String? {
        if tool.hasPrefix("/") { return FileManager.default.isExecutableFile(atPath: tool) ? tool : nil }
        for dir in searchPaths {
            let candidate = dir + "/" + tool
            if FileManager.default.isExecutableFile(atPath: candidate) { return candidate }
        }
        return nil
    }

    public func run(_ tool: String, _ arguments: [String], in directory: URL?) async throws -> ProcessResult {
        try await launch(tool, arguments, in: directory, timeout: nil)
    }

    public func run(_ tool: String, _ arguments: [String], timeout: TimeInterval) async throws -> ProcessResult {
        try await launch(tool, arguments, in: nil, timeout: timeout)
    }

    /// Resumes the continuation exactly once: with the result, or with a timeout, whichever comes first.
    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<ProcessResult, any Error>?
        init(_ continuation: CheckedContinuation<ProcessResult, any Error>) { self.continuation = continuation }
        func resume(with result: Result<ProcessResult, any Error>) {
            lock.lock()
            let c = continuation
            continuation = nil
            lock.unlock()
            c?.resume(with: result)
        }
    }

    private func launch(_ tool: String, _ arguments: [String], in directory: URL?, timeout: TimeInterval?) async throws -> ProcessResult {
        guard let executable = locate(tool) else { throw ProcessError.notFound(tool) }
        let env = environment
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<ProcessResult, any Error>) in
            let once = Once(continuation)
            DispatchQueue.global().async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: executable)
                process.arguments = arguments
                process.environment = env
                if let directory { process.currentDirectoryURL = directory }
                let out = Pipe(), err = Pipe()
                process.standardOutput = out
                process.standardError = err
                process.standardInput = FileHandle.nullDevice
                do { try process.run() } catch {
                    once.resume(with: .failure(ProcessError.notFound("\(tool): \(error.localizedDescription)")))
                    return
                }
                if let timeout {
                    // Answer even if a helper process the tool started keeps the pipes open.
                    let pid = process.processIdentifier
                    DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                        guard process.isRunning else { return }
                        process.terminate()
                        once.resume(with: .success(ProcessResult(status: ProcessResult.timedOutStatus,
                                                                 stderr: "no answer after \(Int(timeout)) s")))
                        DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
                            if process.isRunning { kill(pid, SIGKILL) }
                        }
                    }
                }
                // Drain both pipes concurrently so a chatty tool can't dead-lock on a full pipe.
                final class Box: @unchecked Sendable { var data = Data() }
                let errBox = Box()
                let group = DispatchGroup()
                group.enter()
                DispatchQueue.global().async {
                    errBox.data = err.fileHandleForReading.readDataToEndOfFile()
                    group.leave()
                }
                let outData = out.fileHandleForReading.readDataToEndOfFile()
                group.wait()
                let errData = errBox.data
                process.waitUntilExit()
                once.resume(with: .success(ProcessResult(
                    status: process.terminationStatus,
                    stdout: String(decoding: outData, as: UTF8.self),
                    stderr: String(decoding: errData, as: UTF8.self))))
            }
        }
    }
}
