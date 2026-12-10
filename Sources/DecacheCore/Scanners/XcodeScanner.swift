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

        // DerivedData older than the threshold.
        for dir in fs.childDirectories(context.paths.derivedData) {
            let mtime = fs.modificationDate(dir)
            let age = context.daysSince(mtime)
            guard age >= context.settings.derivedDataDays else { continue }
            items.append(.removal(section, path: dir, detail: "DerivedData · \(age) days old", lastUsed: mtime))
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

        // Simulators whose runtime is gone.
        if context.runner.locate("xcrun") != nil {
            items.append(CleanupItem(id: "\(section.rawValue):simctl-delete-unavailable", section: section,
                                     title: "Simulators for removed runtimes",
                                     detail: "xcrun simctl delete unavailable",
                                     disposition: .remove, risk: .none,
                                     action: .command(executable: "xcrun", arguments: ["simctl", "delete", "unavailable"])))
        } else {
            notes.append("Xcode command-line tools not found")
        }
        return ScanOutput(items: items, notes: notes)
    }
}
