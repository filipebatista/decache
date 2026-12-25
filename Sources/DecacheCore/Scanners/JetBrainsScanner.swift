import Foundation

/// Old JetBrains IDE and Android Studio caches/logs (one folder per product and version) and Toolbox leftovers.
public struct JetBrainsScanner: CleanupScanner {
    public let section: SectionID = .jetbrains

    public init() {}

    /// A folder name like `IntelliJIdea2026.2`, split into product key and numeric version.
    struct VersionedFolder: Equatable {
        var name: String
        /// Product, with `IdeaIC`/`IdeaIU` folded into `IntelliJIdea`.
        var product: String
        var year: Int
        var minor: Int
        /// Third part, when there is one (`AndroidStudio2025.1.2`).
        var patch: Int

        init?(_ name: String) {
            guard let m = name.range(of: #"^[A-Za-z]+[0-9]{4}\.[0-9]+(\.[0-9]+)?$"#, options: .regularExpression), m == name.startIndex..<name.endIndex,
                  let firstDigit = name.firstIndex(where: \.isNumber) else { return nil }
            let prefix = String(name[..<firstDigit])
            let parts = name[firstDigit...].split(separator: ".")
            guard parts.count >= 2, let y = Int(parts[0]), let mi = Int(parts[1]) else { return nil }
            self.name = name
            self.product = (prefix == "IdeaIC" || prefix == "IdeaIU") ? "IntelliJIdea" : prefix
            self.year = y
            self.minor = mi
            self.patch = parts.count > 2 ? Int(parts[2]) ?? 0 : 0
        }

        func isNewer(than other: VersionedFolder) -> Bool {
            (year, minor, patch) > (other.year, other.minor, other.patch)
        }
    }

    public func scan(_ context: ScanContext) async -> ScanOutput {
        let fs = context.fileSystem
        var items: [CleanupItem] = []
        // Android Studio keeps its folders under Google, next to other Google apps: only its own are looked at.
        let bases = [(context.paths.jetbrainsCaches, ""), (context.paths.jetbrainsLogs, ""),
                     (context.paths.googleCaches, "AndroidStudio"), (context.paths.googleLogs, "AndroidStudio")]
        for (base, prefix) in bases where fs.isDirectory(base) {
            let folders = fs.childDirectories(base).filter { $0.lastPathComponent.hasPrefix(prefix) }
                .compactMap { url in VersionedFolder(url.lastPathComponent).map { (url, $0) } }
            let byProduct = Dictionary(grouping: folders, by: { $0.1.product })
            for product in byProduct.keys.sorted() {
                let group = byProduct[product]!
                guard let newest = group.max(by: { $1.1.isNewer(than: $0.1) }) else { continue }
                for (url, folder) in group where folder != newest.1 {
                    items.append(.removal(section, path: url,
                                          detail: "older version — \(newest.1.name) is present",
                                          // The folder's own date barely moves while the IDE runs; its children's do.
                                          lastUsed: fs.newestModificationDate(in: url)))
                }
            }
        }
        let toolbox = context.paths.jetbrainsCaches.appendingPathComponent("Toolbox")
        for (sub, detail) in [("backup", "Toolbox rollback copies"), ("download", "Toolbox installer downloads")] {
            let url = toolbox.appendingPathComponent(sub)
            if fs.exists(url) {
                items.append(.removal(section, path: url, title: "Toolbox/\(sub)", detail: detail))
            }
        }
        return ScanOutput(items: items)
    }
}
