import Foundation

/// iOS/watchOS/tvOS/visionOS simulators and runtimes.
///
/// Stale simulators (runtime missing, never booted, or idle for `deviceIdleDays`) become
/// `xcrun simctl delete <udid>` candidates with `settings.cleanDevices`; otherwise `.info`.
/// Runtimes are only ever reported.
public struct IOSSimulatorScanner: CleanupScanner {
    public let section: SectionID = .iosSimulators

    public init() {}

    struct Device: Decodable, Equatable {
        var name: String
        var udid: String
        var state: String?
        var isAvailable: Bool?
        var dataPath: String?
        var lastBootedAt: String?

        var isBooted: Bool { state == "Booted" }
    }

    struct DeviceList: Decodable {
        var devices: [String: [Device]]
    }

    /// (runtime label, device) pairs, sorted by runtime then name.
    static func parseDevices(_ json: String) -> [(runtime: String, device: Device)]? {
        guard let list = try? JSONDecoder().decode(DeviceList.self, from: Data(json.utf8)) else { return nil }
        return list.devices.keys.sorted().flatMap { key in
            let label = key.split(separator: ".").last.map(String.init) ?? key
            return list.devices[key]!.sorted { $0.name < $1.name }.map { (label, $0) }
        }
    }

    static func parseDate(_ s: String?) -> Date? {
        guard let s, !s.isEmpty else { return nil }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s)
    }

    static func listDevices(_ runner: any ProcessRunning) async -> [(runtime: String, device: Device)]? {
        guard let out = await runner.output("xcrun", ["simctl", "list", "devices", "--json"], timeout: 60) else { return nil }
        return parseDevices(out)
    }

    static func udid(of item: CleanupItem) -> String? {
        let prefix = "\(SectionID.iosSimulators.rawValue):"
        guard item.id.hasPrefix(prefix) else { return nil }
        let rest = String(item.id.dropFirst(prefix.count))
        return rest.hasPrefix("runtime:") ? nil : rest
    }

    public func scan(_ context: ScanContext) async -> ScanOutput {
        guard context.runner.locate("xcrun") != nil else {
            return ScanOutput(notes: ["Xcode command-line tools not found"], unavailable: "Xcode tools not found")
        }
        var items: [CleanupItem] = []
        var notes: [String] = []
        let settings = context.settings

        if let devices = await Self.listDevices(context.runner) {
            if devices.isEmpty { notes.append("No simulators") }
            for (runtime, d) in devices {
                let id = "\(section.rawValue):\(d.udid)"
                let path = d.dataPath.flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: false) }
                let lastBooted = Self.parseDate(d.lastBootedAt)
                let available = d.isAvailable ?? true
                let idle = lastBooted.map { context.daysSince($0) }

                if d.isBooted {
                    items.append(CleanupItem(id: id, section: section, title: d.name, detail: "\(runtime) · booted",
                                             disposition: .keep, path: path, lastUsed: lastBooted))
                    continue
                }
                let stale = !available || idle == nil || idle! >= settings.deviceIdleDays
                let when: String
                if !available { when = "runtime missing" }
                else if let idle { when = "booted \(idle) days ago" }
                else { when = "never booted" }

                if !stale {
                    items.append(CleanupItem(id: id, section: section, title: d.name, detail: "\(runtime) · \(when)",
                                             disposition: .keep, path: path, lastUsed: lastBooted))
                } else if settings.cleanDevices {
                    items.append(CleanupItem(id: id, section: section, title: d.name, detail: "\(runtime) · \(when)",
                                             disposition: .remove, risk: .rebuildCost,
                                             action: .command(executable: "xcrun", arguments: ["simctl", "delete", d.udid]),
                                             path: path, lastUsed: lastBooted,
                                             consequence: available
                                                 ? "Removes this simulator and everything installed or saved inside it. You can create a new one in Xcode."
                                                 : nil,
                                             holdsUserState: available))
                } else {
                    items.append(CleanupItem(id: id, section: section, title: d.name,
                                             detail: "\(runtime) · \(when) — turn on device cleanup to remove",
                                             disposition: .info, risk: .rebuildCost, path: path, lastUsed: lastBooted))
                }
            }
        } else {
            notes.append("Could not read the simulator list")
        }

        // Runtimes: report only.
        if let r = try? await context.runner.run("xcrun", ["simctl", "runtime", "list"], timeout: 60), r.succeeded {
            let platforms = ["iOS", "watchOS", "tvOS", "visionOS"]
            for raw in r.lines {
                let line = raw.trimmingCharacters(in: .whitespaces)
                guard !line.isEmpty, line.contains("("), platforms.contains(where: { line.contains($0) }) else { continue }
                items.append(CleanupItem(id: "\(section.rawValue):runtime:\(line)", section: section, title: line,
                                         detail: "never removed automatically — use Xcode → Settings → Components",
                                         disposition: .info))
            }
        } else {
            notes.append("Couldn't list simulator runtimes (needs Xcode 15 or later)")
        }
        return ScanOutput(items: items, notes: notes)
    }

    public func revalidate(_ item: CleanupItem, in context: ScanContext) async -> Revalidation {
        guard let udid = Self.udid(of: item) else { return .ok }
        guard let devices = await Self.listDevices(context.runner) else { return .ok }
        guard let match = devices.first(where: { $0.device.udid == udid }) else { return .gone }
        return match.device.isBooted ? .changed("booted") : .ok
    }
}
