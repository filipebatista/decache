import Foundation

/// npm / uv / pip / CocoaPods caches and Homebrew downloads.
public struct PackageCacheScanner: CleanupScanner {
    public let section: SectionID = .packageCaches

    public init() {}

    static let caches: [(relative: String, title: String, detail: String)] = [
        (".npm/_cacache", "npm cache", "npm download cache"),
        (".cache/uv", "uv cache", "uv package cache"),
        ("Library/Caches/pip", "pip cache", "pip download cache"),
        ("Library/Caches/CocoaPods", "CocoaPods cache", "CocoaPods download cache"),
    ]

    public func scan(_ context: ScanContext) async -> ScanOutput {
        let fs = context.fileSystem
        var items: [CleanupItem] = []
        for cache in Self.caches {
            let url = context.paths.home.appendingPathComponent(cache.relative)
            if fs.isDirectory(url) {
                items.append(.removal(section, path: url, title: cache.title, detail: cache.detail))
            }
        }
        if context.runner.locate("brew") != nil,
           let out = await context.runner.output("brew", ["--cache"]) {
            let cachePath = out.trimmingCharacters(in: .whitespacesAndNewlines)
            // isDirectory: false keeps the URL without a trailing slash, like the other paths.
            let url = URL(fileURLWithPath: cachePath, isDirectory: false)
            if !cachePath.isEmpty, fs.isDirectory(url) {
                items.append(CleanupItem(id: "\(section.rawValue):brew-cleanup", section: section,
                                         title: "Homebrew downloads",
                                         detail: "brew cleanup -s --prune=all",
                                         disposition: .remove, risk: .none,
                                         action: .command(executable: "brew", arguments: ["cleanup", "-s", "--prune=all"]),
                                         path: url))
            }
        }
        return ScanOutput(items: items)
    }
}
