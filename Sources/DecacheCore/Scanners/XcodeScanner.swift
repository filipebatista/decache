import Foundation

/// Old DerivedData, old iOS DeviceSupport folders and simulators of removed runtimes.
public struct XcodeScanner: CleanupScanner {
    public let section: SectionID = .xcode

    /// DeviceSupport folders kept (newest by modification date).
    static let keepDeviceSupport = 2

    public init() {}

    public func scan(_ context: ScanContext) async -> ScanOutput {
        let fs = context.fileSystem
        var items: [CleanupItem] = []
        var notes: [String] = []

        // DerivedData older than the threshold. Folders are named after the project they belong to
        // (from info.plist) instead of "App-<hash>"; when two share a name, a short hash tells them apart.
        var derived: [(dir: URL, mtime: Date?, age: Int, name: String)] = []
        for dir in fs.childDirectories(context.paths.derivedData) {
            // Newest of the folder and its direct children: a build changes those, not always the folder itself.
            let mtime = fs.newestModificationDate(in: dir)
            let age = context.daysSince(mtime)
            guard age >= context.settings.derivedDataDays else { continue }
            derived.append((dir, mtime, age, Self.projectName(of: dir) ?? dir.lastPathComponent))
        }
        let nameCounts = Dictionary(derived.map { ($0.name, 1) }, uniquingKeysWith: +)
        for entry in derived {
            var title = entry.name
            if (nameCounts[entry.name] ?? 0) > 1, let hash = entry.dir.lastPathComponent.split(separator: "-").last {
                title += " (\(hash.prefix(4)))"
            }
            items.append(.removal(section, path: entry.dir, title: title,
                                  detail: "DerivedData · \(entry.age) days old", lastUsed: entry.mtime))
        }

        // DeviceSupport: keep the newest two.
        let support = fs.childDirectories(context.paths.deviceSupport)
            .map { ($0, fs.modificationDate($0) ?? .distantPast) }
            .sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.lastPathComponent > $1.0.lastPathComponent }
        for (index, entry) in support.enumerated() {
            if index < Self.keepDeviceSupport {
                items.append(.kept(section, path: entry.0, title: entry.0.lastPathComponent,
                                   detail: "one of the \(Self.keepDeviceSupport) newest DeviceSupport folders",
                                   lastUsed: entry.1))
            } else {
                items.append(.removal(section, path: entry.0,
                                      detail: "older DeviceSupport — re-copied when that device is connected again",
                                      risk: .rebuildCost, lastUsed: entry.1))
            }
        }

        // Simulators whose runtime is gone: offered only when there are some (a read-only listing tells).
        if context.runner.locate("xcrun") != nil {
            let listing = await context.runner.output("xcrun", ["simctl", "list", "devices", "unavailable"], timeout: 60) ?? ""
            let dead = listing.split(whereSeparator: \.isNewline).filter { $0.contains("(unavailable") }.count
            if dead > 0 {
                items.append(CleanupItem(id: "\(section.rawValue):simctl-delete-unavailable", section: section,
                                         title: "Simulators for removed runtimes",
                                         detail: dead == 1 ? "1 simulator Xcode can no longer start"
                                                           : "\(dead) simulators Xcode can no longer start",
                                         disposition: .remove, risk: .none,
                                         action: .command(executable: "xcrun", arguments: ["simctl", "delete", "unavailable"])))
            }
        } else {
            notes.append("Xcode command-line tools not found")
        }
        return ScanOutput(items: items, notes: notes)
    }

    /// Xcode may have built the project again since the scan.
    public func revalidate(_ item: CleanupItem, in context: ScanContext) async -> Revalidation {
        guard case .deletePath(let url)? = item.action else { return .ok }
        guard context.fileSystem.exists(url) else { return .gone }
        guard url.deletingLastPathComponent().path == context.paths.derivedData.path else { return .ok }
        let age = context.daysSince(context.fileSystem.newestModificationDate(in: url))
        return age < context.settings.derivedDataDays ? .changed("Xcode used it again") : .ok
    }

    /// The project a DerivedData folder belongs to: the name of `WorkspacePath` in its `info.plist`
    /// ("/Users/me/App/App.xcworkspace" → "App"). `nil` when the file is missing or unreadable.
    static func projectName(of derivedDataFolder: URL) -> String? {
        let plist = derivedDataFolder.appendingPathComponent("info.plist")
        guard let data = try? Data(contentsOf: plist),
              let object = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
              let dict = object as? [String: Any],
              let path = dict["WorkspacePath"] as? String, !path.isEmpty else { return nil }
        let name = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
        return name.isEmpty ? nil : name
    }
}
