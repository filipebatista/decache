import Foundation

/// What's inside Docker Desktop's disk image, and prune commands depending on `settings.dockerMode`.
/// Volumes are never touched.
public struct DockerScanner: CleanupScanner {
    public let section: SectionID = .docker

    public init() {}

    /// Shown in report-only mode. The command line replaces it, since it has no Settings.
    public static let reportOnlyNote = "Docker is set to offer unused images only. Change this in Settings."

    /// `docker info` can hang for good while Docker Desktop starts or is stuck; a scan must still finish.
    static let infoTimeout: TimeInterval = 20
    static let listTimeout: TimeInterval = 60

    /// One line of `docker system df --format '{{json .}}'`.
    struct DFRow: Decodable, Equatable {
        var type: String
        var size: String
        var reclaimable: String

        enum CodingKeys: String, CodingKey {
            case type = "Type", size = "Size", reclaimable = "Reclaimable"
        }

        var sizeBytes: Int64 { DockerScanner.parseSize(size) }
        var reclaimableBytes: Int64 { DockerScanner.parseSize(reclaimable) }
    }

    /// "6.186GB (24%)", "21.39GB", "0B", "512.3kB" → bytes. Docker prints decimal units (kB = 1000 bytes).
    /// Unknown input is 0.
    static func parseSize(_ text: String) -> Int64 {
        let token = text.trimmingCharacters(in: .whitespaces).split(separator: " ").first.map(String.init) ?? ""
        let number = token.prefix { $0.isNumber || $0 == "." }
        let unit = token.dropFirst(number.count).trimmingCharacters(in: .whitespaces)
        guard let value = Double(number) else { return 0 }
        let multiplier: Double
        switch unit {
        case "B", "": multiplier = 1
        case "kB", "KB": multiplier = 1_000
        case "MB": multiplier = 1_000_000
        case "GB": multiplier = 1_000_000_000
        case "TB": multiplier = 1_000_000_000_000
        default: return 0
        }
        return Int64((value * multiplier).rounded())
    }

    static func parseDF(_ text: String) -> [DFRow] {
        text.split(whereSeparator: \.isNewline).compactMap { line in
            try? JSONDecoder().decode(DFRow.self, from: Data(line.utf8))
        }
    }

    public func scan(_ context: ScanContext) async -> ScanOutput {
        let runner = context.runner
        guard runner.locate("docker") != nil else {
            return ScanOutput(notes: ["Docker isn't installed"], unavailable: "Docker isn't installed")
        }
        let info = try? await runner.run("docker", ["info"], timeout: Self.infoTimeout)
        if info?.timedOut == true {
            return ScanOutput(notes: ["Docker didn't answer — if Docker Desktop is still starting, rescan in a minute"],
                              unavailable: "Docker isn't responding")
        }
        guard let info, info.succeeded else {
            return ScanOutput(notes: ["Docker isn't running — start Docker Desktop to see what's inside its disk image"],
                              unavailable: "Docker isn't running")
        }

        var items: [CleanupItem] = []
        var notes: [String] = []
        let rows = Self.parseDF(await runner.output("docker", ["system", "df", "--format", "{{json .}}"], timeout: Self.listTimeout) ?? "")
        if rows.isEmpty { notes.append("Couldn't read docker system df") }
        for row in rows {
            items.append(CleanupItem(id: "\(section.rawValue):df:\(row.type)", section: section, title: row.type,
                                     detail: "\(ByteFormat.string(row.sizeBytes)) total, \(ByteFormat.string(row.reclaimableBytes)) reclaimable",
                                     bytes: row.sizeBytes, disposition: .info))
        }
        notes.append("Volumes are never touched")

        func row(_ type: String) -> DFRow? { rows.first { $0.type == type } }
        let cacheBytes = row("Build Cache")?.reclaimableBytes ?? 0
        let allBytes = (row("Images")?.sizeBytes ?? 0) + (row("Containers")?.sizeBytes ?? 0)
        let danglingBytes = (await runner.output("docker", ["images", "-f", "dangling=true", "--format", "{{.Size}}"]) ?? "")
            .split(whereSeparator: \.isNewline).reduce(Int64(0)) { $0 + Self.parseSize(String($1)) }
        let stopped = (await runner.output("docker", ["ps", "-aq", "-f", "status=exited", "-f", "status=created"]) ?? "")
            .split(whereSeparator: \.isNewline).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.count

        let builderPrune = CleanupItem(id: "\(section.rawValue):builder-prune", section: section, title: "Build cache",
                                       detail: "docker builder prune -af", bytes: cacheBytes, disposition: .remove, risk: .none,
                                       action: .command(executable: "docker", arguments: ["builder", "prune", "-af"]))
        switch context.settings.dockerMode {
        case .reportOnly:
            // Nothing is pre-selected and volumes are never touched, but unused images are the one thing
            // worth offering: it is usually most of what Docker holds, and it is always a Review-first row.
            let unusedBytes = row("Images")?.reclaimableBytes ?? 0
            if unusedBytes > 0 {
                items.append(CleanupItem(id: "\(section.rawValue):unused-images", section: section, title: "Unused images",
                                         detail: "Images that no container is using", bytes: unusedBytes,
                                         disposition: .remove, risk: .dataLoss,
                                         action: .command(executable: "docker", arguments: ["image", "prune", "-af"]),
                                         consequence: "Removes images that no container is using. Docker downloads them again the next time you need them."))
            }
            notes.append(Self.reportOnlyNote)
        case .safe:
            items.append(builderPrune)
            items.append(CleanupItem(id: "\(section.rawValue):image-prune", section: section, title: "Dangling images",
                                     detail: "docker image prune -f (untagged images only)", bytes: danglingBytes,
                                     disposition: .remove, risk: .none,
                                     action: .command(executable: "docker", arguments: ["image", "prune", "-f"])))
        case .all:
            items.append(CleanupItem(id: "\(section.rawValue):system-prune", section: section,
                                     title: "Stopped containers and unused images",
                                     detail: "removes \(stopped) stopped containers and every image no running container uses",
                                     bytes: allBytes, disposition: .remove, risk: .dataLoss,
                                     action: .command(executable: "docker", arguments: ["system", "prune", "-af"])))
            items.append(builderPrune)
        }
        return ScanOutput(items: items, notes: notes)
    }
}
