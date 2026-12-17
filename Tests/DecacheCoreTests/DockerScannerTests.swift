import Foundation
import Testing
@testable import DecacheCore
import DecacheTestSupport

@Suite("DockerScanner")
struct DockerScannerTests {
    static let df = """
    {"Active":"4","Reclaimable":"6.186GB (24%)","Size":"25.56GB","TotalCount":"12","Type":"Images"}
    {"Active":"2","Reclaimable":"17.26MB (100%)","Size":"17.26MB","TotalCount":"3","Type":"Containers"}
    {"Active":"0","Reclaimable":"0B","Size":"0B","TotalCount":"0","Type":"Local Volumes"}
    {"Active":"0","Reclaimable":"21.39GB","Size":"21.39GB","TotalCount":"184","Type":"Build Cache"}

    """

    static let gb: Double = 1_000_000_000
    static func bytes(_ v: Double, _ unit: Double) -> Int64 { Int64((v * unit).rounded()) }

    func runner() -> FakeProcessRunner {
        let r = FakeProcessRunner()
        r.on("docker", ["info"], stdout: "Server Version: 28.0.1")
        r.on("docker", ["system", "df"], stdout: Self.df)
        r.on("docker", ["images", "-f", "dangling=true"], stdout: "1.2GB\n512.3kB\n")
        r.on("docker", ["ps", "-aq"], stdout: "a1b2c3\nd4e5f6\n")
        return r
    }

    func context(_ mode: DockerMode, _ r: FakeProcessRunner) -> (TempHome, ScanContext) {
        let home = TempHome()
        var s = Settings(); s.dockerMode = mode
        return (home, home.context(s, runner: r))
    }

    @Test func sizeParsing() {
        #expect(DockerScanner.parseSize("6.186GB (24%)") == Self.bytes(6.186, Self.gb))
        #expect(DockerScanner.parseSize("21.39GB") == Self.bytes(21.39, Self.gb))
        #expect(DockerScanner.parseSize("0B") == 0)
        #expect(DockerScanner.parseSize("512.3kB") == Self.bytes(512.3, 1000))
        #expect(DockerScanner.parseSize("12KB") == 12_000)
        #expect(DockerScanner.parseSize("17.26MB") == Self.bytes(17.26, 1_000_000))
        #expect(DockerScanner.parseSize("1.5TB") == Self.bytes(1.5, Self.gb * 1000))
        #expect(DockerScanner.parseSize("100B") == 100)
        #expect(DockerScanner.parseSize("garbage") == 0)
        #expect(DockerScanner.parseSize("") == 0)
    }

    @Test func reportOnly() async {
        let r = runner()
        let (_, ctx) = context(.reportOnly, r)
        let out = await DockerScanner().scan(ctx)
        let removable = out.items.filter { $0.disposition == .remove }
        #expect(removable.map(\.id) == ["docker:unused-images"])
        let rows = out.items.filter { $0.id.hasPrefix("docker:df:") }
        #expect(rows.map(\.title) == ["Images", "Containers", "Local Volumes", "Build Cache"])
        #expect(rows[0].detail == "25.6 GB total, 6.2 GB reclaimable")
        #expect(rows[3].detail == "21.4 GB total, 21.4 GB reclaimable")
        #expect(out.notes.contains("Volumes are never touched"))
        let unused = removable[0]
        #expect(unused.action == .command(executable: "docker", arguments: ["image", "prune", "-af"]))
        #expect(unused.bytes == Self.bytes(6.186, Self.gb))
        #expect(unused.risk == .dataLoss && !unused.selectedByDefault)
        #expect(out.items.first { $0.id == "docker:summary" } == nil)
        #expect(out.notes.contains { $0.contains("unused images only") })
        #expect(r.calls(to: "docker").allSatisfy { !$0.contains("prune") })
    }

    @Test func reportOnlyWithNothingReclaimable() async {
        let r = FakeProcessRunner()
        r.on("docker", ["info"], stdout: "Server Version: 28.0.1")
        r.on("docker", ["system", "df"], stdout: """
        {"Active":"1","Reclaimable":"0B","Size":"1.1GB","TotalCount":"3","Type":"Images"}

        """)
        let (_, ctx) = context(.reportOnly, r)
        let out = await DockerScanner().scan(ctx)
        #expect(!out.items.contains { $0.disposition == .remove })
    }

    @Test func safeMode() async {
        let (_, ctx) = context(.safe, runner())
        let out = await DockerScanner().scan(ctx)
        let candidates = out.items.filter { $0.disposition == .remove }
        #expect(candidates.count == 2)
        #expect(candidates[0].action == .command(executable: "docker", arguments: ["builder", "prune", "-af"]))
        #expect(candidates[0].bytes == Self.bytes(21.39, Self.gb) && candidates[0].risk == .none)
        #expect(candidates[1].action == .command(executable: "docker", arguments: ["image", "prune", "-f"]))
        #expect(candidates[1].bytes == Self.bytes(1.2, Self.gb) + Self.bytes(512.3, 1000))
        #expect(candidates[1].risk == .none)
        #expect(candidates.allSatisfy { $0.selectedByDefault })
    }

    @Test func allMode() async {
        let (_, ctx) = context(.all, runner())
        let out = await DockerScanner().scan(ctx)
        let candidates = out.items.filter { $0.disposition == .remove }
        #expect(candidates.count == 2)
        let prune = candidates[0]
        #expect(prune.action == .command(executable: "docker", arguments: ["system", "prune", "-af"]))
        #expect(prune.risk == .dataLoss && !prune.selectedByDefault)
        #expect(prune.bytes == Self.bytes(25.56, Self.gb) + Self.bytes(17.26, 1_000_000))
        #expect(prune.detail == "removes 2 stopped containers and every image no running container uses")
        #expect(candidates[1].action == .command(executable: "docker", arguments: ["builder", "prune", "-af"]))
    }

    @Test func notRunningOrNotInstalled() async {
        let r = FakeProcessRunner()
        r.on("docker", ["info"], status: 1, stderr: "Cannot connect to the Docker daemon")
        let (_, ctx) = context(.all, r)
        let out = await DockerScanner().scan(ctx)
        #expect(out.items.isEmpty)
        #expect(out.notes == ["Docker isn't running — start Docker Desktop to see what's inside its disk image"])
        #expect(out.unavailable == "Docker isn't running")

        let (_, ctx2) = context(.all, FakeProcessRunner())
        let none = await DockerScanner().scan(ctx2)
        #expect(none.items.isEmpty && none.notes == ["Docker isn't installed"])
        #expect(none.unavailable == "Docker isn't installed")
    }
}
