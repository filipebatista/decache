import Foundation
import Testing
@testable import DecacheCore
import DecacheTestSupport

@Suite("Cancellation")
struct CancellationTests {
    /// Runs `work` in a task that is already cancelled when it starts.
    func cancelled<T: Sendable>(_ work: @escaping @Sendable () async -> T) async -> T {
        let task = Task { () -> T in
            while !Task.isCancelled { await Task.yield() }
            return await work()
        }
        task.cancel()
        return await task.value
    }

    @Test func measuringStops() async {
        let home = TempHome()
        for i in 0..<20 { home.dir("big/\(i)", kb: 64) }
        let url = home.at("big")
        #expect(SizeCalculator().allocatedSize(of: url) >= 20 * 64 * 1024)
        #expect(await cancelled { SizeCalculator().allocatedSize(of: url) } < 64 * 1024)
    }

    @Test func projectSearchesStop() async {
        let home = TempHome()
        home.file("Projects/app/settings.gradle", contents: "")
        home.file("Projects/app/gradle/wrapper/gradle-wrapper.properties", contents: "distributionUrl=x/gradle-8.9-bin.zip")
        home.dir("Projects/app/.git")
        home.dir("Projects/app/build", kb: 4)
        let root = home.at("Projects"), fs = FileSystem(home: home.url)
        @Sendable func found() -> [Int] {
            [ProjectDiscovery.repositories(in: [root], fileSystem: fs).count,
             ProjectDiscovery.buildFiles(under: root, fs).count,
             GradleVersionScanner.wrapperFiles(under: root, fs).count,
             ProjectBuildScanner.outputFolders(in: root.appendingPathComponent("app"), otherCheckouts: [], includeBuilds: true,
                                               includeSandboxes: false, fileSystem: fs).count]
        }
        #expect(found().allSatisfy { $0 > 0 })
        #expect(await cancelled { found() } == [0, 0, 0, 0])
    }

    /// The re-check before removal reads the projects again. Cancelled half-way it could miss the one that uses
    /// the item, so a cancelled run must not remove anything on the strength of it.
    @Test func cancellingDuringTheRecheckRemovesNothing() async {
        let home = TempHome()
        home.dir(".gradle/caches/8.5", kb: 4)
        let item = CleanupItem.removal(.gradleVersions, path: home.at(".gradle/caches/8.5"), detail: "unused")
        let ctx = home.context(runner: FakeProcessRunner())
        let scanner = CancelsWhileScanning(item: item)
        let summary = await Task {
            await Executor(engine: Engine(scanners: [scanner])).execute([item], context: ctx)
        }.value
        #expect(summary.wasCancelled && summary.results.isEmpty)
        #expect(home.exists(".gradle/caches/8.5"))
    }
}

/// Still offers its item, but the task is cancelled while it looks.
private struct CancelsWhileScanning: CleanupScanner {
    let section: SectionID = .gradleVersions
    let rescansBeforeRemoval = true
    let item: CleanupItem

    func scan(_ context: ScanContext) async -> ScanOutput {
        withUnsafeCurrentTask { $0?.cancel() }
        return ScanOutput(items: [item])
    }
}
