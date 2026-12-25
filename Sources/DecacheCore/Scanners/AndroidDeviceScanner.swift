import Foundation

/// Android emulators (AVDs) and SDK system images.
///
/// Emulators idle for `deviceIdleDays` and images no emulator uses become candidates only with
/// `settings.cleanDevices`; otherwise they are reported as `.info`. The image of an emulator that is
/// itself being removed no longer counts as used.
public struct AndroidDeviceScanner: CleanupScanner {
    public let section: SectionID = .androidDevices

    public init() {}

    public func scan(_ context: ScanContext) async -> ScanOutput {
        let fs = context.fileSystem
        let settings = context.settings
        let avdHome = context.paths.avdHome
        let imagesRoot = context.paths.androidSDK.appendingPathComponent("system-images")
        guard fs.isDirectory(avdHome) || fs.isDirectory(imagesRoot) else {
            return ScanOutput(notes: ["No Android emulators or system images found"])
        }

        var items: [CleanupItem] = []
        var usedImages = Set<String>()

        let avds = fs.childDirectories(avdHome).filter { $0.pathExtension == "avd" }
        for avd in avds {
            let name = avd.deletingPathExtension().lastPathComponent
            let image = Self.imageSysdir(of: avd, fs)
            let imageLabel = image.map(Self.shortImage) ?? "unknown image"
            let last = fs.newestModificationDate(in: avd)
            let idle = context.daysSince(last)

            if Self.isRunning(avd, fs) {
                if let image { usedImages.insert(image) }
                items.append(.kept(section, path: avd, title: name, detail: "running", lastUsed: last))
                continue
            }
            if idle >= settings.deviceIdleDays {
                if settings.cleanDevices {
                    // Removed: its image no longer counts as used.
                    items.append(.removal(section, path: avd, title: name,
                                          detail: "last used \(idle) days ago · \(imageLabel)",
                                          risk: .rebuildCost, lastUsed: last,
                                          consequence: "Removes the emulator with its apps, signed-in accounts and saved files. You can create a new one in Device Manager.",
                                          holdsUserState: true))
                } else {
                    if let image { usedImages.insert(image) }
                    items.append(CleanupItem(section: section, title: name,
                                             detail: "unused \(idle) days — turn on device cleanup to remove",
                                             disposition: .info, risk: .rebuildCost, path: avd, lastUsed: last))
                }
            } else {
                if let image { usedImages.insert(image) }
                items.append(.kept(section, path: avd, title: name,
                                   detail: "used \(idle) days ago · \(imageLabel)", lastUsed: last))
            }
        }

        for image in fs.glob(imagesRoot, "*/*/*") where fs.isDirectory(image) {
            let rel = "system-images/" + image.pathComponents.suffix(3).joined(separator: "/")
            let title = Self.shortImage(rel)
            if usedImages.contains(rel) {
                items.append(.kept(section, path: image, title: title, detail: "used by an emulator"))
            } else if settings.cleanDevices {
                items.append(.removal(section, path: image, title: title, detail: "no emulator uses it", risk: .rebuildCost))
            } else {
                items.append(CleanupItem(section: section, title: title,
                                         detail: "no emulator uses it — turn on device cleanup to remove",
                                         disposition: .info, risk: .rebuildCost, path: image))
            }
        }
        return ScanOutput(items: items)
    }

    public func revalidate(_ item: CleanupItem, in context: ScanContext) async -> Revalidation {
        guard let path = item.path else { return .ok }
        let fs = context.fileSystem
        guard fs.exists(path) else { return .gone }
        if path.pathExtension == "avd", Self.isRunning(path, fs) { return .changed("running") }
        // Started and closed again since the scan: no lock left, but newer files.
        if path.pathExtension == "avd", let seen = item.lastUsed, let now = fs.newestModificationDate(in: path),
           now.timeIntervalSince(seen) > 1 { return .changed("used since the scan") }
        return .ok
    }

    public func didRemove(_ item: CleanupItem, in context: ScanContext) async {
        guard let path = item.path else { return }
        let fs = context.fileSystem
        let avdHome = context.paths.avdHome.standardizedFileURL
        let imagesRoot = context.paths.androidSDK.appendingPathComponent("system-images").standardizedFileURL
        let parent = path.deletingLastPathComponent().standardizedFileURL

        if path.pathExtension == "avd", parent.path == avdHome.path {
            let ini = avdHome.appendingPathComponent(path.deletingPathExtension().lastPathComponent + ".ini")
            guard fs.exists(ini) else { return }
            // The emulator is only listed with its .ini, so in Trash mode it has to be recoverable too.
            if context.settings.deletionMode(for: section) == .trash { _ = try? fs.trash(ini) } else { try? fs.remove(ini) }
            return
        }
        // system-images/<api>/<tag>/<abi>: tidy up <tag> and <api> when empty, never above system-images.
        let standardized = path.standardizedFileURL.path
        guard standardized.hasPrefix(imagesRoot.path + "/") else { return }
        var dir = parent
        for _ in 0..<2 {
            guard dir.path.hasPrefix(imagesRoot.path + "/") else { break }
            fs.removeIfEmpty(dir)
            dir = dir.deletingLastPathComponent().standardizedFileURL
        }
    }

    // MARK: Helpers

    /// `image.sysdir.1=` from `config.ini`, trailing slashes removed.
    static func imageSysdir(of avd: URL, _ fs: FileSystem) -> String? {
        guard let text = fs.readText(avd.appendingPathComponent("config.ini")) else { return nil }
        for line in text.split(whereSeparator: \.isNewline) {
            let l = line.trimmingCharacters(in: .whitespaces)
            guard l.hasPrefix("image.sysdir.1") else { continue }
            guard let eq = l.firstIndex(of: "=") else { continue }
            guard l[..<eq].trimmingCharacters(in: .whitespaces) == "image.sysdir.1" else { continue }
            var value = l[l.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            while value.hasSuffix("/") { value.removeLast() }
            return value.isEmpty ? nil : value
        }
        return nil
    }

    /// An emulator holds `*.lock` files/folders while it runs.
    static func isRunning(_ avd: URL, _ fs: FileSystem) -> Bool {
        fs.children(avd).contains { $0.lastPathComponent.hasSuffix(".lock") }
    }

    /// "system-images/android-34/google_apis/arm64-v8a" → "android-34/google_apis/arm64-v8a".
    static func shortImage(_ rel: String) -> String {
        rel.hasPrefix("system-images/") ? String(rel.dropFirst("system-images/".count)) : rel
    }
}
