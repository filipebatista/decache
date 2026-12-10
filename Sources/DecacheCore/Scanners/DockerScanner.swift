import Foundation

/// What's inside Docker Desktop's disk image, and prune commands depending on `settings.dockerMode`.
/// Volumes are never touched.
public struct DockerScanner: CleanupScanner {
    public let section: SectionID = .docker

    public init() {}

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
            return ScanOutput(notes: ["Docker isn't installed"])
        }
        guard let info = try? await runner.run("docker", ["info"]), info.succeeded else {
            return ScanOutput(notes: ["Docker isn't running — start Docker Desktop to see what's inside its disk image"])
        }

        var items: [CleanupItem] = []
        var notes: [String] = []
        let rows = Self.parseDF(await runner.output("docker", ["system", "df", "--format", "{{json .}}"]) ?? "")
        if rows.isEmpty { notes.append("Couldn't read docker system df") }
        for row in rows {
            items.append(CleanupItem(id: "\(section.rawValue):df:\(row.type)", section: section, title: row.type,
                                     detail: "\(row.type) · \(ByteFormat.string(row.sizeBytes)) total, \(ByteFormat.string(row.reclaimableBytes)) reclaimable",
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
            items.append(CleanupItem(id: "\(section.rawValue):summary", section: section, title: "What a prune would free",
                                     detail: "safe: ~\(ByteFormat.string(cacheBytes + danglingBytes)) (build cache + dangling images) · "
                                        + "all: up to ~\(ByteFormat.string(allBytes + cacheBytes)) (also \(stopped) stopped container(s) and every image no running container uses)",
                                     disposition: .info))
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
